"""The real ``claude_edit`` activity: relays one job to claude-runner over
the socket named by ``WFU_RUNNER_SOCKET`` (``wfu.protocol``) and treats
everything the runner sends as untrusted.

Retry caps (contract decision 4): the heartbeat details (``RelayHeartbeat``)
count the runs that reached the runner and the ``RunnerBusy`` refusals across
activity attempts; the error at the cap is raised non-retryable. A connection
that ends without a single line counts as a refusal: systemd closes the
connections past ``MaxConnections=1`` without starting the runner, and the
runner's first line is sent before it reads anything.
"""

import asyncio
import json
import os
import re
import struct
import unicodedata
from collections.abc import Awaitable, Callable
from dataclasses import asdict, fields
from datetime import datetime
from typing import Any, TypeVar

from temporalio import activity
from temporalio.converter import value_to_type
from temporalio.exceptions import ApplicationError

from wfu import api, errors, hold, protocol, timing
from wfu.models import (
    CiFacts,
    ClaudeEditRequest,
    ClaudeOutcome,
    ClaudeStatus,
    LintFact,
    RelayHeartbeat,
    TagSite,
)
from wfu.protocol import Failure, Progress, Result, RunnerRequest

SHA = re.compile(r"[0-9a-f]{40}")
JOB_ID = re.compile(r"[0-9a-f-]{1,64}")
DETAIL = re.compile(r"[ -~]{0,200}")
NOT_TEXT_CATEGORIES = {"Cc", "Cf", "Co", "Cs", "Zl", "Zp"}
"""Control, format (bidi included), private-use and surrogate characters and
line/paragraph separators; newline and tab are allowed."""
MAX_LINT_FACTS = 20
MAX_MESSAGE = 4096
MAX_NOTE = 2000
FAILURE_TYPES = {
    errors.CLAUDE_USAGE_LIMIT,
    errors.CLAUDE_AUTH_FAILED,
    errors.CLAUDE_BILLING,
    errors.CLAUDE_NO_CHANGE,
    errors.CLAUDE_BUDGET_EXCEEDED,
    errors.RUNNER_BUSY,
    errors.POLICY_VIOLATION,
    errors.RUNNER_FAILED,
}


FINAL_PREPARE_ERRORS = {errors.PATCH_DOES_NOT_APPLY, errors.LEASE_REJECTED}
"""``prepare_bundle`` errors that a retry cannot change; claude_edit's retry
policy does not list them, so they are re-raised non-retryable."""

T = TypeVar("T")


async def _core(call: Awaitable[T], prev: RelayHeartbeat) -> T:
    """Await a core call. Its errors are re-raised with their type, message,
    retryability, retry delay and details, plus ``SessionDetails`` of the
    earlier attempts as the last detail (an earlier attempt may have started
    sessions); ``FINAL_PREPARE_ERRORS`` become non-retryable. Any other
    exception becomes an ApplicationError typed by its class name, as
    Temporal would convert it, with the same last detail."""
    sessions = errors.SessionDetails(prev.sessions_started)
    try:
        return await call
    except ApplicationError as e:
        raise ApplicationError(
            e.message,
            *e.details,
            sessions,
            type=e.type,
            non_retryable=e.non_retryable or e.type in FINAL_PREPARE_ERRORS,
            next_retry_delay=e.next_retry_delay,
        ) from e
    except Exception as e:
        raise ApplicationError(str(e), sessions, type=type(e).__name__) from e


class Malformed(Exception):
    """The runner broke the protocol after its first line. ``sessions`` is
    the last count it reported."""

    def __init__(self, reason: str, sessions: int) -> None:
        super().__init__(reason)
        self.sessions = sessions


def _decode(cls: type, data: Any) -> Any:
    """``data`` as ``cls``, refusing unknown fields and wrong types."""
    if not isinstance(data, dict) or not set(data) <= {f.name for f in fields(cls)}:
        raise ValueError(f"not a {cls.__name__}")
    try:
        value = value_to_type(cls, data)
    except (TypeError, KeyError) as e:
        raise ValueError(f"not a {cls.__name__}") from e
    for f in fields(cls):
        v = data.get(f.name, "")
        if f.type in (str, int) and type(v) is not f.type:
            raise ValueError(f"{cls.__name__}.{f.name} is not {f.type.__name__}")
    return value


def parse_line(line: bytes) -> Progress | Result | Failure:
    """One runner line, strictly validated; ValueError otherwise."""
    data = json.loads(line)
    kind = data.get("type") if isinstance(data, dict) else None
    cls = {"progress": Progress, "result": Result, "failure": Failure}.get(kind)
    if cls is None:
        raise ValueError("unknown line type")
    value = _decode(cls, data)
    if not 0 <= value.sessions_started <= 1:
        raise ValueError("sessions_started out of range")
    if isinstance(value, Failure):
        if value.error_type not in FAILURE_TYPES or not DETAIL.fullmatch(value.detail):
            raise ValueError("invalid failure")
        if value.reset_at is not None and (
            value.error_type != errors.CLAUDE_USAGE_LIMIT
            or value.reset_at.utcoffset() is None
        ):
            raise ValueError("reset_at naive or without a usage limit")
    return value


async def exchange(
    reader: asyncio.StreamReader,
    writer: asyncio.StreamWriter,
    request: RunnerRequest,
    bundle: bytes,
    on_progress: Callable[[int], None],
) -> Result | Failure | None:
    """Send the request and bundle, then read until the final line.

    Returns None when the connection ends before any line; raises
    ``Malformed`` for a protocol break after it, and when sending stalls or
    no line comes for three ``timing.RUNNER_HEARTBEAT`` intervals.
    ``on_progress`` gets the session count of every progress line after the
    first. The write side is left open: closing it tells the runner to kill
    the job.
    """
    deadline = 3 * timing.RUNNER_HEARTBEAT.total_seconds()
    line = json.dumps(asdict(request), default=_json_default).encode() + b"\n"
    try:
        writer.write(line + struct.pack(">Q", len(bundle)) + bundle)
        await asyncio.wait_for(writer.drain(), deadline)
    except ConnectionError:
        pass
    except TimeoutError as e:
        raise Malformed("runner stopped reading", 0) from e
    sessions, lines = 0, 0
    while True:
        try:
            raw = await asyncio.wait_for(reader.readline(), deadline)
        except ConnectionError:
            raw = b""
        except ValueError as e:
            raise Malformed("line too long", sessions) from e
        except TimeoutError as e:
            raise Malformed("runner silent", sessions) from e
        if not raw:
            if lines == 0:
                return None
            raise Malformed("EOF before the final line", sessions)
        try:
            if not raw.endswith(b"\n"):
                raise ValueError("truncated line")
            value = parse_line(raw)
        except ValueError as e:
            raise Malformed(f"line: {e}", sessions) from e
        lines += 1
        sessions = value.sessions_started
        if not isinstance(value, Progress):
            return value
        if lines > 1:
            on_progress(sessions)


def _json_default(value: Any) -> Any:
    if isinstance(value, datetime):
        return value.isoformat()
    raise TypeError(type(value).__name__)


def prompt_lint(facts: CiFacts) -> list[LintFact]:
    """The workflow-carried lint facts that may reach Claude's prompt: the
    first ``MAX_LINT_FACTS`` that ``wfu.cifacts.sanitize`` keeps (core's own
    fixed tools and messages). Temporal is unauthenticated, so these are not
    trusted as given."""
    from wfu import cifacts

    return cifacts.sanitize(CiFacts(lint=facts.lint)).lint[:MAX_LINT_FACTS]


async def _facts(req: ClaudeEditRequest) -> CiFacts | None:
    from wfu import cifacts

    lint = prompt_lint(req.lint_facts) if req.lint_facts else []
    if req.ci_run is None:
        return CiFacts(lint=lint) if lint else None
    ci = await cifacts.fetch_facts(req.key, req.ci_run, None)
    return CiFacts(failures=ci.failures, lint=ci.lint + lint, degraded=ci.degraded)


def _is_text(c: str) -> bool:
    return c in "\n\t" or unicodedata.category(c) not in NOT_TEXT_CATEGORIES


def _sanitize(text: str) -> str:
    return "".join(filter(_is_text, text))[:MAX_NOTE]


def _previous() -> RelayHeartbeat:
    details = activity.info().heartbeat_details
    if not details:
        return RelayHeartbeat()
    if isinstance(details[0], RelayHeartbeat):
        return details[0]
    return value_to_type(RelayHeartbeat, details[0])


def _error(
    error_type: str, message: str, details: Any, non_retryable: bool = False
) -> ApplicationError:
    return ApplicationError(
        message, details, type=error_type, non_retryable=non_retryable
    )


def _outcome(res: Result, start_sha: str, total: int) -> ClaudeOutcome:
    """The outcome of a ``Result``, or the error it amounts to."""
    session = errors.SessionDetails(total)
    if len(json.dumps(res.diff)) > protocol.MAX_DIFF:
        raise _error(
            errors.POLICY_VIOLATION,
            "JSON-encoded diff over protocol.MAX_DIFF",
            errors.PolicyDetails(
                rules=["diff_too_large"], paths=[], sessions_started=total
            ),
        )
    if res.status is ClaudeStatus.CANNOT_REMOVE:
        if res.diff or res.message:
            raise Malformed("cannot_remove with a diff", res.sessions_started)
        message = ""
    else:
        if not res.diff:
            raise _error(errors.CLAUDE_NO_CHANGE, "removed without a diff", session)
        if not res.diff.startswith("diff --git "):
            raise Malformed("diff is not a git diff", res.sessions_started)
        message = res.message.strip()
        if not message or len(message) > MAX_MESSAGE or not all(map(_is_text, message)):
            raise _error(errors.CLAUDE_NO_CHANGE, "empty or invalid message", session)
    return ClaudeOutcome(
        status=res.status,
        start_sha=start_sha,
        diff=res.diff,
        message=message,
        summary=_sanitize(res.summary),
        risk_notes=_sanitize(res.risk_notes),
        sessions_started=total,
    )


@activity.defn(name=api.CLAUDE_EDIT)
async def claude_edit(req: ClaudeEditRequest) -> ClaudeOutcome:
    """Relay one job to claude-runner (design §3.3, §4.1).

    Claude starts from ``wfu.repo.prepare_bundle``'s start commit. Raises the
    runner's ``Failure`` types with ``SessionDetails`` (``UsageLimitDetails``
    for ``ClaudeUsageLimit``, ``PolicyDetails`` for ``PolicyViolation``),
    ``ClaudeNoChange`` for a removal without a usable diff or message, and
    ``RunnerFailed`` for a crash or a protocol break. Before any runner
    connection it raises non-retryable: ``HeldBeforeEdit`` while the hold
    switch is on; ``RunnerFailed`` once earlier attempts
    reached ``timing.CLAUDE_EDIT_MAX_RUNS``; ``InvalidRequest`` for a request
    out of range or a key with no site at ``base_sha``; ``prepare_bundle``'s
    ``PatchDoesNotApply`` and ``LeaseRejected``. Errors of the core calls
    (``prepare_bundle``, ``sites``, ``prompt_context``, ``fetch_facts``) keep
    their type and details and gain ``SessionDetails`` as their last detail.
    ``sessions_started`` everywhere is the total for the job across activity
    attempts.
    """
    prev = _previous()
    activity.heartbeat(prev)
    keep_alive = asyncio.create_task(_keep_alive(prev))
    try:
        return await _relay(req, prev, keep_alive)
    finally:
        keep_alive.cancel()


async def _keep_alive(prev: RelayHeartbeat) -> None:
    """Heartbeats ``prev`` every ``timing.RUNNER_HEARTBEAT`` while the core
    calls, the bundle transfer and the runner's start give no progress."""
    while True:
        await asyncio.sleep(timing.RUNNER_HEARTBEAT.total_seconds())
        activity.heartbeat(prev)


async def _relay(
    req: ClaudeEditRequest, prev: RelayHeartbeat, keep_alive: asyncio.Task
) -> ClaudeOutcome:
    from wfu import repo

    hold.refuse_if_held(errors.SessionDetails(prev.sessions_started))
    if prev.runs >= timing.CLAUDE_EDIT_MAX_RUNS:
        raise _error(
            errors.RUNNER_FAILED,
            "run cap reached",
            errors.SessionDetails(prev.sessions_started),
            non_retryable=True,
        )
    if (
        not 1 <= req.attempt <= timing.MAX_ATTEMPTS
        or not JOB_ID.fullmatch(req.job_id)
        or not SHA.fullmatch(req.base_sha)
    ):
        raise _error(
            errors.INVALID_REQUEST,
            "invalid request",
            errors.SessionDetails(prev.sessions_started),
            non_retryable=True,
        )
    start_sha, bundle = await _core(
        repo.prepare_bundle(req.key, req.base_sha, req.fresh_base), prev
    )

    async def sites_at_base() -> list[TagSite]:
        async with repo.locked():
            return await repo.sites(req.key, req.base_sha)

    base_sites = await _core(sites_at_base(), prev)
    if not base_sites:
        raise _error(
            errors.INVALID_REQUEST,
            "the key has no site at base_sha",
            errors.SessionDetails(prev.sessions_started),
            non_retryable=True,
        )
    # base_sites, not prompt_context's sites: those are re-derived after a
    # second fetch and come back empty if the branch moved in between.
    _, evidence = await _core(repo.prompt_context(req.key, start_sha), prev)
    request = RunnerRequest(
        version=protocol.VERSION,
        job_id=req.job_id,
        attempt=req.attempt,
        key=req.key,
        start_sha=start_sha,
        base_sha=req.base_sha,
        sites=base_sites,
        evidence=evidence,
        facts=await _core(_facts(req), prev),
    )
    runs = prev.runs + 1

    def beat(sessions: int) -> None:
        keep_alive.cancel()
        activity.heartbeat(
            RelayHeartbeat(prev.sessions_started + sessions, runs, prev.busy)
        )

    final: Result | Failure | None | Malformed
    try:
        reader, writer = await asyncio.open_unix_connection(
            os.environ["WFU_RUNNER_SOCKET"], limit=protocol.MAX_RESULT_LINE + 1
        )
    except OSError:
        final = None
    else:
        try:
            final = await exchange(reader, writer, request, bundle, beat)
        except Malformed as e:
            final = e
        finally:
            writer.close()

    if final is None or (
        isinstance(final, Failure) and final.error_type == errors.RUNNER_BUSY
    ):
        busy = prev.busy + 1
        activity.heartbeat(RelayHeartbeat(prev.sessions_started, prev.runs, busy))
        raise _error(
            errors.RUNNER_BUSY,
            "runner busy or unreachable",
            errors.SessionDetails(prev.sessions_started),
            non_retryable=busy >= timing.CLAUDE_EDIT_MAX_BUSY,
        )

    try:
        if isinstance(final, Result):
            beat(final.sessions_started)
            return _outcome(
                final, start_sha, prev.sessions_started + final.sessions_started
            )
    except Malformed as e:
        final = e
    sessions = (
        final.sessions if isinstance(final, Malformed) else final.sessions_started
    )
    total = prev.sessions_started + sessions
    beat(sessions)
    if isinstance(final, Malformed) or final.error_type == errors.RUNNER_FAILED:
        raise _error(
            errors.RUNNER_FAILED,
            f"runner failed: {final if isinstance(final, Malformed) else final.detail}",
            errors.SessionDetails(total),
            non_retryable=runs >= timing.CLAUDE_EDIT_MAX_RUNS,
        )
    if final.error_type == errors.CLAUDE_USAGE_LIMIT:
        details: Any = errors.UsageLimitDetails(total, final.reset_at)
    elif final.error_type == errors.POLICY_VIOLATION:
        details = errors.PolicyDetails(
            rules=["diff_too_large"], paths=[], sessions_started=total
        )
    else:
        details = errors.SessionDetails(total)
    raise _error(final.error_type, final.detail or final.error_type, details)
