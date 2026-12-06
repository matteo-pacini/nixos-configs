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
from collections.abc import Callable
from dataclasses import asdict, fields
from datetime import datetime
from typing import Any

from temporalio import activity
from temporalio.converter import value_to_type
from temporalio.exceptions import ApplicationError

from wfu import api, errors, protocol, timing
from wfu.models import (
    CiFacts,
    ClaudeEditRequest,
    ClaudeOutcome,
    ClaudeStatus,
    LintFact,
    RelayHeartbeat,
)
from wfu.protocol import Failure, Progress, Result, RunnerRequest

SHA = re.compile(r"[0-9a-f]{40}")
JOB_ID = re.compile(r"[0-9a-f-]{1,64}")
DETAIL = re.compile(r"[ -~]{0,200}")
NOT_TEXT_CATEGORIES = {"Cc", "Cf", "Co", "Cs", "Zl", "Zp"}
"""Control, format (bidi included), private-use and surrogate characters and
line/paragraph separators; newline and tab are allowed."""
LINT_TEMPLATES = {
    ("commits.sh", "subject is not type(scope): summary"),
    ("commits.sh", "closing keyword before a foreign ref"),
    ("commits.sh", "failed"),
    ("nixfmt", "parse error"),
    ("nixfmt", "not formatted"),
    ("tag-grammar", "tag in a patch file"),
    ("tag-grammar", "malformed tag"),
}
"""The only (tool, message) pairs core's push lints produce (wfu.push
``_commits_sh``/``_nixfmt``, wfu.tags ``lint``). LOCAL COPY: core keeps
them as literals; it should export this set so the two cannot drift."""
MAX_LINT_FACTS = 20
LOCATION = re.compile(r"PR body|[A-Za-z0-9._/+-]{1,200}(:[0-9]{1,7}(:[0-9]{1,7})?)?")
MAX_ENCODED_DIFF = 256 << 10
"""Bytes of the diff as Temporal's JSON converter encodes it (non-ASCII is
escaped to ``\\uXXXX``, up to 12 bytes per character). The outcome, and later
``last_pushable``/``pending_push`` in continue-as-new input, must stay under
Temporal's 2 MB payload limit; a real removal is a few KiB and the gate caps
it at 500 changed lines, so 256 KiB leaves room for both."""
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


def filter_lint(facts: CiFacts) -> list[LintFact]:
    """The first ``MAX_LINT_FACTS`` facts whose (tool, message) is one of
    ``LINT_TEMPLATES``; a location that is not a repo path[:line[:col]] or
    ``PR body`` is dropped. Workflow-carried facts are not trusted: Temporal
    is unauthenticated, and these reach Claude's prompt."""
    kept = []
    for fact in facts.lint:
        if (fact.tool, fact.message) not in LINT_TEMPLATES:
            continue
        location = (
            fact.location
            if fact.location and LOCATION.fullmatch(fact.location)
            else None
        )
        kept.append(LintFact(tool=fact.tool, message=fact.message, location=location))
    return kept[:MAX_LINT_FACTS]


async def _facts(req: ClaudeEditRequest) -> CiFacts | None:
    from wfu import cifacts

    lint = filter_lint(req.lint_facts) if req.lint_facts else []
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
    if len(json.dumps(res.diff)) > MAX_ENCODED_DIFF:
        raise _error(
            errors.POLICY_VIOLATION,
            "diff over 256 KiB encoded",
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
    ``RunnerFailed`` for a crash or a protocol break. ``prepare_bundle``'s
    ``PatchDoesNotApply`` and ``LeaseRejected`` are re-raised non-retryable,
    with their details, before any runner connection. ``sessions_started``
    everywhere is the total for the job across activity attempts.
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
            errors.RUNNER_FAILED,
            "invalid request",
            errors.SessionDetails(prev.sessions_started),
            non_retryable=True,
        )
    try:
        start_sha, bundle = await repo.prepare_bundle(
            req.key, req.base_sha, req.fresh_base
        )
    except ApplicationError as e:
        if e.type not in FINAL_PREPARE_ERRORS:
            raise
        raise ApplicationError(
            e.message, *e.details, type=e.type, non_retryable=True
        ) from e
    sites, evidence = await repo.prompt_context(req.key, start_sha)
    request = RunnerRequest(
        version=protocol.VERSION,
        job_id=req.job_id,
        attempt=req.attempt,
        key=req.key,
        start_sha=start_sha,
        base_sha=req.base_sha,
        sites=sites,
        evidence=evidence,
        facts=await _facts(req),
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
