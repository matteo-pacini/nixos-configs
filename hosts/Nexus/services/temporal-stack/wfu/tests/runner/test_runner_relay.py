"""ACT rows of the claude_edit relay: the activity in an ActivityEnvironment,
talking to a scripted fake runner on a unix socket."""

import asyncio
import sys
from dataclasses import asdict, replace
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest
from runner_harness import (
    DIFF,
    FORGED,
    KEY,
    PROGRESS0,
    PROGRESS1,
    FakeCore,
    FakeRunner,
    failure,
    line,
    result,
)
from temporalio.exceptions import ApplicationError
from temporalio.testing import ActivityEnvironment

from wfu import api, errors, protocol, timing
from wfu.claude_relay import MAX_LINT_FACTS, claude_edit, prompt_lint
from wfu.models import (
    CiErrorClass,
    CiFacts,
    CiFailure,
    ClaudeEditRequest,
    ClaudeStatus,
    LintFact,
    RelayHeartbeat,
    TagSite,
)

pytestmark = pytest.mark.act


@pytest.fixture
async def fake(runner_socket: Path, monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setenv("WFU_RUNNER_SOCKET", str(runner_socket))
    async with FakeRunner(runner_socket) as runner:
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
    fake: FakeRunner,
    core: FakeCore,
    runner_socket: Path,
    monkeypatch: pytest.MonkeyPatch,
):
    monkeypatch.setenv("WFU_RUNNER_SOCKET", str(runner_socket.parent / "missing.sock"))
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
        PROGRESS0
        + failure(errors.CLAUDE_USAGE_LIMIT, 0, reset_at="2027-01-01T00:00:00"),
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
        "naive-reset-at",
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


@pytest.mark.parametrize(
    "final",
    [
        result(diff=DIFF + "-y\n" * (protocol.MAX_DIFF // 3)),
        failure(errors.POLICY_VIOLATION, 1, detail="diff over 1 MiB"),
    ],
    ids=["relay-check", "runner-failure"],
)
async def test_A13_oversized_diff_is_policy_violation_with_sessions(
    fake: FakeRunner, core: FakeCore, final: bytes
):
    fake.scripts = [PROGRESS0 + PROGRESS1 + final]
    env = Env(RelayHeartbeat(2, 1, 0))
    err = await env.error(req())
    assert err.type == errors.POLICY_VIOLATION
    assert err.details[0] == errors.PolicyDetails(
        rules=["diff_too_large"], paths=[], sessions_started=3
    )
    assert env.beats[-1] == RelayHeartbeat(3, 2, 0)


@pytest.mark.parametrize("call", ["prepare_bundle", "fetch_facts"])
async def test_G05_github_auth_failure_passes_through_non_retryable(
    fake: FakeRunner,
    core: FakeCore,
    monkeypatch: pytest.MonkeyPatch,
    call: str,
):
    async def fail(*args):
        raise ApplicationError("token", type=errors.GITHUB_AUTH_FAILED)

    module = "wfu.cifacts" if call == "fetch_facts" else "wfu.repo"
    monkeypatch.setattr(sys.modules[module], call, fail)
    fake.scripts = [PROGRESS0 + result()]
    err = await Env().error(req(ci_run=7))
    assert err.type == errors.GITHUB_AUTH_FAILED
    assert fake.requests == []
    policy = api.activity_options(api.CLAUDE_EDIT)["retry_policy"]
    assert errors.GITHUB_AUTH_FAILED in policy.non_retryable_error_types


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


@pytest.mark.parametrize(
    "fields",
    [{"attempt": 0}, {"attempt": 4}, {"job_id": "../x"}, {"base_sha": "B" * 40}],
    ids=["attempt-0", "attempt-4", "job-id", "base-sha"],
)
async def test_N04_invalid_request_never_reaches_the_runner(
    fake: FakeRunner, core: FakeCore, fields: dict
):
    err = await Env().error(req(**fields))
    assert err.type == errors.INVALID_REQUEST and err.non_retryable
    assert err.details[0] == errors.SessionDetails(0)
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
            LintFact(tool="nixfmt", message="parse error", location="host.nix:3:1"),
            LintFact(tool="nixfmt", message=FORGED),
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
                LintFact("nixfmt", "parse error", "host.nix:3:1"),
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
    assert err.details == ({"why": "base"}, errors.SessionDetails(0))


async def test_U06_prepare_lease_rejected_is_final(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    err = await final_prepare_error(fake, core, monkeypatch, errors.LEASE_REJECTED)
    assert (err.type, err.non_retryable) == (errors.LEASE_REJECTED, True)
    assert err.details == ({"why": "base"}, errors.SessionDetails(0))


async def test_P08_other_prepare_errors_pass_through_unchanged(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    async def prepare_bundle(key, base_sha, fresh_base):
        raise ApplicationError("transient", type=errors.GITHUB_TRANSIENT)

    monkeypatch.setattr(sys.modules["wfu.repo"], "prepare_bundle", prepare_bundle)
    err = await Env().error(req())
    assert (err.type, err.non_retryable) == (errors.GITHUB_TRANSIENT, False)


async def test_A15_silent_runner_hits_the_read_deadline(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    monkeypatch.setattr(timing, "RUNNER_HEARTBEAT", timedelta(milliseconds=50))
    fake.hold = True
    fake.scripts = [PROGRESS0 + PROGRESS1]
    err = await Env().error(req())
    assert err.type == errors.RUNNER_FAILED
    assert err.details[0] == errors.SessionDetails(1)
    await asyncio.wait_for(fake.eof.wait(), 5)


async def test_A07_keep_alive_heartbeats_while_the_bundle_is_prepared(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    monkeypatch.setattr(timing, "RUNNER_HEARTBEAT", timedelta(milliseconds=50))
    slow = sys.modules["wfu.repo"].prepare_bundle

    async def prepare_bundle(key, base_sha, fresh_base):
        await asyncio.sleep(0.4)
        return await slow(key, base_sha, fresh_base)

    monkeypatch.setattr(sys.modules["wfu.repo"], "prepare_bundle", prepare_bundle)
    fake.scripts = [PROGRESS0 + PROGRESS1 + result()]
    prev = RelayHeartbeat(1, 1, 0)
    env = Env(prev)
    outcome = await env.attempt(req())
    assert outcome.sessions_started == 2
    before_runner = env.beats[: env.beats.index(RelayHeartbeat(2, 2, 0))]
    assert len(before_runner) >= 5
    assert set(before_runner) == {prev}


async def test_A08_run_cap_refuses_before_connecting(fake: FakeRunner, core: FakeCore):
    fake.scripts = [PROGRESS0 + PROGRESS1 + result()]
    err = await Env(RelayHeartbeat(2, timing.CLAUDE_EDIT_MAX_RUNS, 0)).error(req())
    assert err.type == errors.RUNNER_FAILED and err.non_retryable
    assert err.details[0] == errors.SessionDetails(2)
    assert core.calls == [] and fake.requests == []


async def test_H18_held_refuses_before_connecting(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    monkeypatch.setenv("WFU_HOLD_BEFORE_EDIT", "1")
    fake.scripts = [PROGRESS0 + PROGRESS1 + result()]
    err = await Env(RelayHeartbeat(1, 1, 0)).error(req())
    assert err.type == errors.HELD_BEFORE_EDIT and err.non_retryable
    assert err.details[-1] == errors.SessionDetails(1)
    assert core.calls == [] and fake.requests == []


async def test_A13_non_ascii_diff_over_the_encoded_cap_is_policy_violation(
    fake: FakeRunner, core: FakeCore
):
    diff = "diff --git a/x b/x\n+" + "\u00e9" * (protocol.MAX_DIFF // 6 + 100) + "\n"
    assert len(diff.encode()) < protocol.MAX_DIFF
    fake.scripts = [PROGRESS0 + PROGRESS1 + result(diff=diff)]
    err = await Env(RelayHeartbeat(1, 1, 0)).error(req())
    assert err.type == errors.POLICY_VIOLATION
    assert err.details[0] == errors.PolicyDetails(
        rules=["diff_too_large"], paths=[], sessions_started=2
    )


async def test_A13_ascii_diff_under_the_encoded_cap_passes(
    fake: FakeRunner, core: FakeCore
):
    diff = DIFF + "-x\n" * (protocol.MAX_DIFF // 4 - 100)
    fake.scripts = [PROGRESS0 + result(diff=diff)]
    assert (await Env().attempt(req())).diff == diff


@pytest.mark.unit
def test_S01_forged_lint_facts_are_dropped_by_core_sanitize():
    push = pytest.importorskip("wfu.push")
    good = LintFact("commits.sh", push.FOREIGN_CLOSE, "PR body")
    facts = CiFacts(
        lint=[
            LintFact("nixfmt", FORGED, None),
            LintFact("nixfmt", push.NOT_FORMATTED + " ", "host.nix"),
            LintFact("curl", push.COMMITS_FAILED),
            good,
            *[LintFact("nixfmt", push.PARSE_ERROR, f"a.nix:{n}") for n in range(30)],
        ]
    )
    kept = prompt_lint(facts)
    assert kept[0].tool == good.tool and kept[0].message == good.message
    assert len(kept) == MAX_LINT_FACTS
    assert all(f.message in push.LINT_MESSAGES for f in kept)


async def test_S01_relay_sanitizes_and_caps_carried_lint(
    fake: FakeRunner, core: FakeCore
):
    lint = CiFacts(
        lint=[
            LintFact("nixfmt", FORGED),
            *[LintFact("nixfmt", "parse error", f"a.nix:{n}") for n in range(30)],
        ]
    )
    fake.scripts = [PROGRESS0 + result()]
    await Env().attempt(req(lint_facts=lint))
    assert ("sanitize", CiFacts(lint=lint.lint)) in core.calls
    sent = fake.requests[0]["facts"]["lint"]
    assert len(sent) == MAX_LINT_FACTS
    assert all(f["message"] == "parse error" for f in sent)


async def test_C04_condition_not_met_passes_through_before_the_runner(
    fake: FakeRunner, core: FakeCore, monkeypatch: pytest.MonkeyPatch
):
    async def not_met(*args):
        raise ApplicationError(
            "not met", type=errors.CONDITION_NOT_MET, non_retryable=True
        )

    monkeypatch.setattr(sys.modules["wfu.repo"], "prompt_context", not_met)
    fake.scripts = [PROGRESS0 + result()]
    err = await Env().error(req())
    assert (err.type, err.non_retryable, err.message) == (
        errors.CONDITION_NOT_MET,
        True,
        "not met",
    )
    assert fake.requests == []


async def test_A13_no_site_at_base_never_reaches_the_runner(
    fake: FakeRunner, core: FakeCore
):
    core.base_sites = []
    fake.scripts = [PROGRESS0 + result()]
    err = await Env(RelayHeartbeat(1, 1, 0)).error(req())
    assert err.type == errors.INVALID_REQUEST and err.non_retryable
    assert err.details[0] == errors.SessionDetails(1)
    assert ("sites", KEY, "b" * 40) in core.calls
    assert not any(c[0] == "prompt_context" for c in core.calls)
    assert fake.requests == []


async def test_A13_request_carries_the_sites_at_base(fake: FakeRunner, core: FakeCore):
    core.base_sites = [TagSite("a.nix", 4)]
    core.context_sites = []
    fake.scripts = [PROGRESS0 + result()]
    await Env().attempt(req())
    assert fake.requests[0]["sites"] == [{"path": "a.nix", "line": 4}]


@pytest.mark.parametrize(
    ("call", "error"),
    [
        (
            "prepare_bundle",
            ApplicationError("token", type=errors.GITHUB_AUTH_FAILED),
        ),
        (
            "prepare_bundle",
            ApplicationError(
                "slow",
                type=errors.GITHUB_TRANSIENT,
                next_retry_delay=timedelta(seconds=42),
            ),
        ),
        (
            "prepare_bundle",
            ApplicationError(
                "behind", {"why": "base"}, type=errors.PATCH_DOES_NOT_APPLY
            ),
        ),
        (
            "sites",
            RuntimeError("git grep failed"),
        ),
        (
            "prompt_context",
            ApplicationError("flap", type=errors.CONDITION_NOT_MET, non_retryable=True),
        ),
        (
            "fetch_facts",
            ApplicationError("gone", type=errors.REF_NOT_FOUND),
        ),
    ],
    ids=["auth", "transient", "patch", "plain", "condition", "facts"],
)
async def test_A07_pre_runner_error_on_a_retry_reports_earlier_sessions(
    fake: FakeRunner,
    core: FakeCore,
    monkeypatch: pytest.MonkeyPatch,
    call: str,
    error: Exception,
):
    async def fail(*args):
        raise error

    module = "wfu.cifacts" if call == "fetch_facts" else "wfu.repo"
    monkeypatch.setattr(sys.modules[module], call, fail)
    fake.scripts = [PROGRESS0 + result()]
    err = await Env(RelayHeartbeat(2, 1, 0)).error(req(ci_run=7))
    assert fake.requests == []
    assert err.details[-1] == errors.SessionDetails(2)
    if isinstance(error, ApplicationError):
        assert err.type == error.type and err.message == error.message
        assert err.details[:-1] == error.details
        assert err.next_retry_delay == error.next_retry_delay
        final = error.non_retryable or error.type == errors.PATCH_DOES_NOT_APPLY
        assert err.non_retryable == final
    else:
        assert (err.type, err.non_retryable) == ("RuntimeError", False)
