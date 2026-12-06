"""ACT rows of the claude_edit relay: the activity in an ActivityEnvironment,
talking to a scripted fake runner on a unix socket."""

import asyncio
import json
import struct
import sys
from dataclasses import asdict, replace
from datetime import UTC, datetime
from pathlib import Path

import pytest
from runner_harness import KEY, FakeCore
from temporalio.exceptions import ApplicationError
from temporalio.testing import ActivityEnvironment

from wfu import errors, protocol, timing
from wfu.claude_relay import claude_edit
from wfu.models import (
    CiErrorClass,
    CiFacts,
    CiFailure,
    ClaudeEditRequest,
    ClaudeStatus,
    LintFact,
    RelayHeartbeat,
)

pytestmark = pytest.mark.act

DIFF = "diff --git a/host.nix b/host.nix\n--- a/host.nix\n+++ b/host.nix\n@@ -1 +0,0 @@\n-x\n"


def line(**fields) -> bytes:
    return (json.dumps(fields) + "\n").encode()


PROGRESS0 = line(type="progress", sessions_started=0)
PROGRESS1 = line(type="progress", sessions_started=1)


def result(**kw) -> bytes:
    fields = dict(
        type="result",
        status="removed",
        diff=DIFF,
        message="fix(nexus): drop it",
        summary="s",
        risk_notes="r",
        sessions_started=1,
    )
    fields.update(kw)
    return line(**fields)


def failure(error_type: str, sessions: int = 1, **kw) -> bytes:
    return line(type="failure", error_type=error_type, sessions_started=sessions, **kw)


class FakeRunner:
    """Serves each connection with the next script: bytes to send after the
    request and bundle are read, or None to close at once."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self.scripts: list[bytes | None] = []
        self.requests: list[dict] = []
        self.bundles: list[bytes] = []
        self.eof = asyncio.Event()
        self.hold = False

    async def handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter):
        script = self.scripts.pop(0)
        if script is not None:
            self.requests.append(json.loads(await reader.readline()))
            (size,) = struct.unpack(">Q", await reader.readexactly(8))
            self.bundles.append(await reader.readexactly(size))
            writer.write(script)
            await writer.drain()
            if self.hold:
                if await reader.read(1) == b"":
                    self.eof.set()
        writer.close()

    async def __aenter__(self):
        self.server = await asyncio.start_unix_server(self.handle, path=str(self.path))
        return self

    async def __aexit__(self, *exc):
        self.server.close()


@pytest.fixture
async def fake(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    path = tmp_path / "runner.sock"
    monkeypatch.setenv("WFU_RUNNER_SOCKET", str(path))
    async with FakeRunner(path) as runner:
        yield runner


class Env:
    """An ActivityEnvironment whose heartbeat details carry over to the next
    attempt, as the server does."""

    def __init__(self, previous: RelayHeartbeat | None = None) -> None:
        self.env = ActivityEnvironment()
        self.beats: list[RelayHeartbeat] = []
        self.env.on_heartbeat = lambda *d: self.beats.append(d[0])
        if previous is not None:
            self.beats.append(previous)

    async def attempt(self, req: ClaudeEditRequest):
        details = [self.beats[-1]] if self.beats else []
        self.env.info = replace(self.env.info, heartbeat_details=details)
        return await self.env.run(claude_edit, req)

    async def error(self, req: ClaudeEditRequest) -> ApplicationError:
        with pytest.raises(ApplicationError) as e:
            await self.attempt(req)
        return e.value


def req(**kw) -> ClaudeEditRequest:
    fields = dict(
        key=KEY,
        attempt=1,
        job_id="0b1f2c3d-0000-4000-8000-000000000002",
        base_sha="b" * 40,
    )
    fields.update(kw)
    return ClaudeEditRequest(**fields)


async def test_A12_busy_refusals_retry_without_sessions(
    fake: FakeRunner, core: FakeCore
):
    fake.scripts = [
        None,
        PROGRESS0 + failure(errors.RUNNER_BUSY, 0),
        None,
        PROGRESS0 + PROGRESS1 + result(),
    ]
    env = Env(RelayHeartbeat(sessions_started=1, runs=1, busy=0))
    for _ in range(3):
        err = await env.error(req())
        assert err.type == errors.RUNNER_BUSY and not err.non_retryable
        assert err.details[0] == errors.SessionDetails(1)
    assert env.beats[-1] == RelayHeartbeat(1, 1, 3)
    outcome = await env.attempt(req())
    assert outcome.sessions_started == 2
    assert env.beats[-1] == RelayHeartbeat(2, 2, 3)


async def test_A12_busy_cap_is_non_retryable(
    fake: FakeRunner, core: FakeCore, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
):
    monkeypatch.setenv("WFU_RUNNER_SOCKET", str(tmp_path / "missing.sock"))
    env = Env(RelayHeartbeat(0, 0, timing.CLAUDE_EDIT_MAX_BUSY - 1))
    err = await env.error(req())
    assert err.type == errors.RUNNER_BUSY and err.non_retryable


@pytest.mark.parametrize(
    "script",
    [
        PROGRESS0 + b"not json\n",
        PROGRESS0 + PROGRESS1 + b'{"type": "result", "status": "rem',
        PROGRESS0 + PROGRESS1,
        PROGRESS0 + line(type="verdict", sessions_started=1),
        PROGRESS0 + line(type="progress", sessions_started=2),
        PROGRESS0 + failure("Bash", 1),
        PROGRESS0
        + failure(errors.CLAUDE_AUTH_FAILED, 1, reset_at="2026-12-06T00:00:00+00:00"),
        PROGRESS0 + result(status="cannot_remove"),
        PROGRESS0 + result(diff="rm -rf /\n"),
        PROGRESS0 + b"x" * (protocol.MAX_RESULT_LINE + 10) + b"\n",
    ],
    ids=[
        "garbage",
        "truncated-frame",
        "eof",
        "type",
        "sessions",
        "error-type",
        "reset-at",
        "cannot-remove-diff",
        "not-a-diff",
        "line-too-long",
    ],
)
async def test_A13_malformed_output_is_runner_failed(
    fake: FakeRunner, core: FakeCore, script: bytes
):
    fake.scripts = [script]
    err = await Env().error(req())
    assert err.type == errors.RUNNER_FAILED and not err.non_retryable


async def test_A13_runner_failed_at_the_run_cap_is_non_retryable(
    fake: FakeRunner, core: FakeCore
):
    fake.scripts = [
        PROGRESS0 + PROGRESS1 + failure(errors.RUNNER_FAILED, 1, detail="crash")
    ]
    env = Env(RelayHeartbeat(1, timing.CLAUDE_EDIT_MAX_RUNS - 1, 0))
    err = await env.error(req())
    assert err.type == errors.RUNNER_FAILED and err.non_retryable
    assert err.details[0] == errors.SessionDetails(2)


async def test_A13_oversized_diff_is_policy_violation(fake: FakeRunner, core: FakeCore):
    fake.scripts = [PROGRESS0 + result(diff=DIFF + "-y\n" * (protocol.MAX_DIFF // 3))]
    err = await Env().error(req())
    assert err.type == errors.POLICY_VIOLATION
    assert err.details[0] == errors.PolicyDetails(rules=["diff_too_large"], paths=[])


@pytest.mark.parametrize(
    "fields",
    [
        {"message": ""},
        {"message": "  \n"},
        {"message": "fix: ‮drop"},
        {"message": "x" * 5000},
        {"diff": ""},
    ],
    ids=["empty", "blank", "bidi", "too-long", "no-diff"],
)
async def test_A13_empty_or_invalid_message_is_no_change(
    fake: FakeRunner, core: FakeCore, fields: dict
):
    fake.scripts = [PROGRESS0 + result(**fields)]
    err = await Env().error(req())
    assert err.type == errors.CLAUDE_NO_CHANGE
    assert err.details[0] == errors.SessionDetails(1)


async def test_A13_diff_over_500_lines_passes_through(fake: FakeRunner, core: FakeCore):
    big = DIFF + "-x\n" * 600
    fake.scripts = [PROGRESS0 + result(diff=big, summary="ok\x1b[31m⁦")]
    outcome = await Env().attempt(req())
    assert outcome.diff == big
    assert len(outcome.diff.splitlines()) > timing.LAST_PUSHABLE_MAX_LINES
    assert outcome.summary == "ok[31m"
    assert (outcome.status, outcome.start_sha) == (ClaudeStatus.REMOVED, core.start_sha)


async def test_A13_invalid_request_never_reaches_the_runner(
    fake: FakeRunner, core: FakeCore
):
    err = await Env().error(req(attempt=0))
    assert err.type == errors.RUNNER_FAILED and err.non_retryable
    assert core.calls == [] and fake.requests == []


async def test_A07_retry_after_a_heartbeat_timeout_adds_its_session(
    fake: FakeRunner, core: FakeCore
):
    fake.scripts = [PROGRESS0 + PROGRESS1 + PROGRESS1 + result()]
    env = Env(RelayHeartbeat(sessions_started=1, runs=1, busy=0))
    outcome = await env.attempt(req())
    assert outcome.sessions_started == 2
    assert env.beats[1:] == [RelayHeartbeat(1, 1, 0)] + [RelayHeartbeat(2, 2, 0)] * 3
    assert fake.requests[0]["job_id"] == req().job_id


@pytest.mark.parametrize(
    ("error_type", "details"),
    [
        (errors.CLAUDE_AUTH_FAILED, errors.SessionDetails(3)),
        (errors.CLAUDE_BILLING, errors.SessionDetails(3)),
        (errors.CLAUDE_NO_CHANGE, errors.SessionDetails(3)),
        (errors.CLAUDE_BUDGET_EXCEEDED, errors.SessionDetails(3)),
    ],
)
async def test_A04_failures_carry_the_job_total(
    fake: FakeRunner, core: FakeCore, error_type: str, details
):
    fake.scripts = [PROGRESS0 + failure(error_type, 1)]
    err = await Env(RelayHeartbeat(2, 1, 0)).error(req())
    assert err.type == error_type and err.details[0] == details


async def test_A01_usage_limit_carries_reset_and_uncounted_session(
    fake: FakeRunner, core: FakeCore
):
    reset = datetime(2026, 12, 6, 15, 0, tzinfo=UTC)
    fake.scripts = [
        PROGRESS0
        + PROGRESS1
        + failure(errors.CLAUDE_USAGE_LIMIT, 0, reset_at=reset.isoformat())
    ]
    env = Env(RelayHeartbeat(2, 1, 0))
    err = await env.error(req())
    assert err.type == errors.CLAUDE_USAGE_LIMIT
    assert err.details[0] == errors.UsageLimitDetails(2, reset)
    assert env.beats[-1] == RelayHeartbeat(2, 2, 0)


async def test_X10_degraded_ci_facts_and_filtered_lint_reach_the_runner(
    fake: FakeRunner, core: FakeCore
):
    failure_ = CiFailure(
        job="pr-build (Nexus)", step="build", error_class=CiErrorClass.BUILD
    )
    core.facts = CiFacts(failures=[failure_], degraded=True)
    lint = CiFacts(
        lint=[
            LintFact(
                tool="nixfmt", message="bad\x1b[0m format", location="host.nix:3:1"
            ),
            LintFact(tool="nixfmt", message="x", location="/etc/passwd:1 rm"),
            LintFact(tool="curl", message="evil"),
        ]
    )
    fake.scripts = [PROGRESS0 + result()]
    await Env().attempt(req(ci_run=7, lint_facts=lint, fresh_base=True))
    assert ("fetch_facts", KEY, 7, None) in core.calls
    assert ("prepare_bundle", KEY, "b" * 40, True) in core.calls
    sent = fake.requests[0]
    assert sent["facts"] == asdict(
        CiFacts(
            failures=[failure_],
            lint=[
                LintFact("nixfmt", "bad[0m format", "host.nix:3:1"),
                LintFact("nixfmt", "x", None),
            ],
            degraded=True,
        )
    )
    assert sent["start_sha"] == core.start_sha and fake.bundles == [core.bundle]
    assert sent["sites"] == [{"path": "host.nix", "line": 3}]


async def test_U14_cancel_closes_the_runner_connection(
    fake: FakeRunner, core: FakeCore
):
    fake.hold = True
    fake.scripts = [PROGRESS0 + PROGRESS1]
    env = Env()
    task = asyncio.create_task(env.attempt(req()))
    while not fake.requests:
        await asyncio.sleep(0.01)
    await asyncio.sleep(0.05)
    assert not fake.eof.is_set()
    env.env.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    await asyncio.wait_for(fake.eof.wait(), 5)


async def final_prepare_error(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch, error_type: str
) -> ApplicationError:
    async def prepare_bundle(key, base_sha, fresh_base):
        raise ApplicationError("from core", {"why": "base"}, type=error_type)

    monkeypatch.setattr(sys.modules["wfu.repo"], "prepare_bundle", prepare_bundle)
    fake.scripts = [PROGRESS0 + result()]
    err = await Env().error(req())
    assert fake.requests == [] and fake.scripts
    return err


async def test_P08_prepare_patch_does_not_apply_is_final(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    err = await final_prepare_error(
        fake, core, monkeypatch, errors.PATCH_DOES_NOT_APPLY
    )
    assert (err.type, err.non_retryable, err.message) == (
        errors.PATCH_DOES_NOT_APPLY,
        True,
        "from core",
    )
    assert err.details == ({"why": "base"},)


async def test_U06_prepare_lease_rejected_is_final(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    err = await final_prepare_error(fake, core, monkeypatch, errors.LEASE_REJECTED)
    assert (err.type, err.non_retryable) == (errors.LEASE_REJECTED, True)
    assert err.details == ({"why": "base"},)


async def test_P08_other_prepare_errors_pass_through_unchanged(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    async def prepare_bundle(key, base_sha, fresh_base):
        raise ApplicationError("transient", type=errors.GITHUB_TRANSIENT)

    monkeypatch.setattr(sys.modules["wfu.repo"], "prepare_bundle", prepare_bundle)
    err = await Env().error(req())
    assert (err.type, err.non_retryable) == (errors.GITHUB_TRANSIENT, False)
