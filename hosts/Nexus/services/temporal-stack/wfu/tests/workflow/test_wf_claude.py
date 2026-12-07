"""Claude rows of design §8.2 on TS2: limits, auth, crashes, session
accounting."""

import asyncio
from datetime import timedelta

import pytest
from temporalio import activity

from wfu import api, errors, timing
from wfu.errors import PolicyDetails, SessionDetails, UsageLimitDetails
from wfu.models import (
    ClaudeOutcome,
    ClaudeStatus,
    CommentKind,
    ParkReason,
    Phase,
    RelayHeartbeat,
    WfuState,
)
from wfu_harness import Run
from wfu_world import Fail, World, new_key

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

H = timedelta(hours=1)


def limit(after: timedelta | None, sessions: int = 0):
    """A usage-limit rejection resetting ``after`` the attempt (virtual
    time), or without a reset time."""

    def raise_limit(w, req):
        reset = None
        if after is not None:
            reset = activity.info().current_attempt_scheduled_time + after
        raise Fail(
            errors.CLAUDE_USAGE_LIMIT, UsageLimitDetails(sessions, reset)
        ).error()

    return raise_limit


def near(t: timedelta, want: timedelta) -> bool:
    return abs(t - want) < timedelta(minutes=1)


@pytest.mark.parametrize("sessions", [0, 1], ids=["first_response", "after_tool_call"])
async def test_A01_usage_limit_with_reset(ts2_env, sessions):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [limit(timedelta(hours=5), sessions)]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.EDIT)
        assert state.pending_reset_at is not None and state.sessions_used == sessions
        await r.until(Phase.AWAIT_REVIEW)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.sessions_used == sessions + 1
        assert [j.attempt for j in w.claude_jobs] == [1, 1]
        assert any(
            near(t, timedelta(hours=5, minutes=5)) for t in (await r.facts()).timers
        )


async def test_A02_429_without_reset(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [limit(None)]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        assert any(near(t, H) for t in (await r.facts()).timers)
        assert [j.attempt for j in w.claude_jobs] == [1, 1]


async def test_A03_weekly_limit_across_can(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CAN_TEST_ITERATIONS", 1)
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [limit(timedelta(days=6))]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.EDIT)
        carried = [s for s in await r.inputs() if s is not None and s.pending_reset_at]
        assert carried and carried[-1].pending_reset_at == state.pending_reset_at
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(days=1))
        assert any(
            near(t, timedelta(days=6, minutes=5)) for t in (await r.facts()).timers
        )
        assert len(w.claude_jobs) == 2


@pytest.mark.slow
async def test_A04_dead_token(ts2_env):
    w = World(new_key())
    # The runner counts a dead-token end only when a tool ran: none did.
    dead = Fail(errors.CLAUDE_AUTH_FAILED, SessionDetails(0))
    w.script[api.CLAUDE_EDIT] = [dead] * 8
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.AUTH_PARKED_CLAUDE)
        assert state.park_reason == ParkReason.CLAUDE_AUTH
        assert w.record is not None and w.record.phase == Phase.AUTH_PARKED_CLAUDE
        for _ in range(7):
            await r.ff(timedelta(hours=12, minutes=30))
            await r.check(Phase.AUTH_PARKED_CLAUDE)
        assert len(w.claude_jobs) == 8
        assert (await r.state()).sessions_used == 0
        await r.ff(timedelta(hours=12, minutes=30))
        await r.until(Phase.AWAIT_REVIEW)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert [c.kind for c in w.comments.values()] == [CommentKind.CLAUDE_AUTH]
        assert [j.attempt for j in w.claude_jobs] == [1] * 9
        assert state.sessions_used == 1


@pytest.mark.parametrize("kind", [errors.CLAUDE_BILLING, errors.CLAUDE_AUTH_FAILED])
async def test_A05_org_not_allowed_or_billing(ts2_env, kind):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(kind, SessionDetails(0))]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.AUTH_PARKED_CLAUDE)
        assert state.auth_return_phase == Phase.EDIT and w.ref_updates == []


async def test_A07_heartbeat_timeout_then_retry(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CLAUDE_EDIT_HEARTBEAT", timedelta(seconds=2))

    async def stall(w, req):
        activity.heartbeat(RelayHeartbeat(1, 1, 0))
        await asyncio.sleep(3600)

    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [stall]
    async with Run(ts2_env, w) as r:
        await r.start(settle=False)
        await r.until(Phase.AWAIT_REVIEW)
        state = await r.check(Phase.AWAIT_REVIEW)
        first, second = w.claude_jobs
        assert first.job_id == second.job_id and first.attempt == second.attempt == 1
        assert state.sessions_used == 2
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 1


async def test_A08_repeated_crashes(ts2_env):
    w = World(new_key())
    crash = Fail(errors.RUNNER_FAILED, SessionDetails(2), non_retryable=True)
    w.script[api.CLAUDE_EDIT] = [crash, crash, crash]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.SESSIONS_EXHAUSTED
        assert state.sessions_used == 6 and state.attempt == 1
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 3


async def test_A09_max_turns_or_budget(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(errors.CLAUDE_BUDGET_EXCEEDED, SessionDetails(1))]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert [j.attempt for j in w.claude_jobs] == [1, 2]
        assert state.sessions_used == 2 and w.log is not None and w.log.attempts == 2


async def test_A10_no_diff_three_times(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(errors.CLAUDE_NO_CHANGE, SessionDetails(1))] * 3
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert [j.attempt for j in w.claude_jobs] == [1, 2, 3]
        assert w.ref_updates == [] and w.prs_opened == []
        assert w.record is not None and w.record.attempts_counted == 3
        assert (await r.facts()).activities[api.PUSH_BRANCH] == 0


async def test_A11_cannot_remove(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [
        ClaudeOutcome(ClaudeStatus.CANNOT_REMOVE, "0" * 40, "", "", "no", "", 1)
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CANNOT_REMOVE and w.ref_updates == []


async def test_A12_runner_busy(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(errors.RUNNER_BUSY, SessionDetails(0))] * 3
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.sessions_used == 1 and len(w.claude_jobs) == 4
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 1


async def test_A15_claude_edit_past_timeouts(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CLAUDE_EDIT_TIMEOUT", timedelta(seconds=2))
    monkeypatch.setattr(timing, "CLAUDE_EDIT_HEARTBEAT", timedelta(seconds=30))

    async def past_45m(w, req):
        activity.heartbeat(RelayHeartbeat(1, 1, 0))
        await asyncio.sleep(3600)

    def killed_at_40m(w, req):
        raise Fail(errors.RUNNER_FAILED, SessionDetails(2), non_retryable=True).error()

    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [past_45m, killed_at_40m]
    async with Run(ts2_env, w) as r:
        await r.start(settle=False)
        await r.until(Phase.AWAIT_REVIEW)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.sessions_used == 3 and state.attempt == 1
        assert [j.attempt for j in w.claude_jobs] == [1, 1, 1]
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 2


@pytest.mark.parametrize(
    ("after", "timer"),
    [
        pytest.param(
            -timedelta(hours=2),
            timedelta(minutes=5),
            id="in_the_past",
            marks=pytest.mark.slow,
        ),
        pytest.param(timedelta(days=12), timedelta(days=8), id="beyond_8d"),
    ],
)
async def test_A16_reset_at_clamped(ts2_env, after, timer):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [limit(after)]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(days=1))
        assert any(near(t, timer) for t in (await r.facts()).timers)
        assert len(w.claude_jobs) == 2


async def test_A13_policy_violation_from_claude_edit(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [
        Fail(
            errors.POLICY_VIOLATION,
            PolicyDetails(["diff_too_large"], [], sessions_started=1),
            non_retryable=True,
        )
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.POLICY_VIOLATION
        assert state.sessions_used == 1 and w.pushes == []


async def test_A16_usage_limit_as_sixth_session(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [limit(timedelta(days=6), sessions=1)]
    async with Run(ts2_env, w) as r:
        await r.start(WfuState(w.key, sessions_used=5))
        await r.ff(timedelta(hours=1))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.SESSIONS_EXHAUSTED
        assert state.sessions_used == 6 and len(w.claude_jobs) == 1


async def test_A07_unknown_failure_counts_max_runs(ts2_env):
    w = World(new_key())
    w.broken[api.CLAUDE_EDIT] = Fail("PayloadsTooLarge")
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(hours=1))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.SESSIONS_EXHAUSTED
        assert state.sessions_used == 3 * timing.CLAUDE_EDIT_MAX_RUNS
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 3
        policy_attempts = timing.CLAUDE_EDIT_MAX_RUNS + timing.CLAUDE_EDIT_MAX_BUSY
        assert len(w.claude_jobs) == 3 * policy_attempts


async def test_A07_pre_runner_failure_counts_no_session(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(errors.GITHUB_TRANSIENT)] * (
        timing.CLAUDE_EDIT_MAX_RUNS + timing.CLAUDE_EDIT_MAX_BUSY
    )
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(hours=1))
        state = await r.check(Phase.AWAIT_REVIEW)
        # One EDIT exhausted its retries before reaching the runner: no
        # session counted; the next EDIT's session is the only one.
        assert state.sessions_used == 1
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 2
