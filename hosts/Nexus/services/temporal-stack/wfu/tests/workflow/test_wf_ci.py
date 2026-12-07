"""CI rows of design §8.2 on TS2."""

from datetime import UTC, timedelta

import pytest
from temporalio.api.enums.v1 import EventType

from wfu import api, timing
from wfu.models import CiState, CiStatus, CommentKind, ParkReason, Phase
from wfu_harness import Run
from wfu_world import World, ci, new_key, red, red_first, run_of, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)


async def test_X01_green(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.await_review_started_at is not None and state.ci_run is None


async def test_X02_red_then_fixed(ts2_env):
    w = World(new_key(), ci=red_first())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=10))
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.attempt == 2
        assert w.claude_jobs[1].ci_run == run_of(w.ref_updates[0])
        assert w.calls[api.CI_STATUS] == 3


async def test_X03_red_three_times(ts2_env):
    w = World(new_key(), ci=red())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(minutes=10))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert len(w.claude_jobs) == 3 and w.pr is not None and w.pr.draft
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 3


async def test_X04_never_starts(ts2_env):
    w = World(new_key(), ci=ci(CiState.NO_RUN))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=M)
        await r.ff(timedelta(minutes=7))
        assert (await r.state()).phase == Phase.WAIT_CI
        await r.ff(timedelta(minutes=5))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CI_NO_RUN
        assert w.pr is not None and w.pr.draft


@pytest.mark.slow
async def test_X05_stuck(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CI_POLL_SLOW", timedelta(minutes=30))
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=M)
        await r.ff(timedelta(hours=5, minutes=50))
        assert (await r.state()).phase == Phase.WAIT_CI
        await r.ff(timedelta(minutes=40))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CI_CEILING


async def test_X06_superseded(ts2_env):
    w = World(new_key())
    w.script[api.CI_STATUS] = [
        CiStatus(CiState.CANCELLED, run_id=1),
        CiStatus(CiState.PENDING, run_id=2),
        CiStatus(CiState.GREEN, run_id=2),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.claude_jobs) == 1 and w.calls[api.CI_STATUS] == 3


async def test_X07_cancelled_and_takeover(ts2_env):
    w = World(new_key(), ci=ci(CiState.CANCELLED))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=M)
        await r.ff(timedelta(minutes=3))
        w.user_push()
        await r.ff(timedelta(minutes=2))
        await r.check(Phase.HUMAN_TOOK_OVER)
        assert len(w.claude_jobs) == 1


async def test_X08_infra_rerun_by_user(ts2_env):
    w = World(new_key())
    w.script[api.CI_STATUS] = [CiStatus(CiState.INFRA, run_id=1)] * 3
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert [c.kind for c in w.comments.values()] == [CommentKind.INFRA_RERUN]
        assert (await r.facts()).activities[api.COMMENT] == 1


async def test_X09_rerun_flips_red_to_green(ts2_env):
    w = World(new_key())
    w.script[api.CI_STATUS] = [CiStatus(CiState.RED, run_id=7)]
    w.ci = lambda world, head: CiStatus(CiState.GREEN, run_id=7, run_attempt=2)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.claude_jobs) == 1


async def test_X13_conflict_fresh_base(ts2_env):
    w = World(new_key())
    w.script[api.CI_STATUS] = [CiStatus(CiState.CONFLICT, mergeable=False)]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=M)
        w.advance_master(3)
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        second = w.claude_jobs[1]
        assert second.attempt == 2 and second.fresh_base and second.base_sha == sha(4)
        assert w.pushes[1].expected_remote == w.ref_updates[0]
        assert w.prs_opened == [100]


async def test_X13_conflict_at_attempt_3(ts2_env):
    w = World(new_key(), ci=ci(CiState.CONFLICT))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(minutes=10))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert [j.attempt for j in w.claude_jobs] == [1, 2, 3]


@pytest.mark.slow
async def test_X14_infra_nobody_reruns(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CI_POLL_SLOW", timedelta(minutes=30))
    w = World(new_key(), ci=ci(CiState.INFRA))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(hours=1))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CI_CEILING
        kinds = [c.kind for c in w.comments.values()]
        assert kinds.count(CommentKind.INFRA_RERUN) == 1
        assert kinds.count(CommentKind.PARKED) == 1


async def test_X16_ceiling_across_can_and_auth_parked(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CI_POLL_SLOW", timedelta(minutes=30))
    monkeypatch.setattr(timing, "CAN_TEST_ITERATIONS", 2)
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await r.start()
        started = (await r.until(Phase.WAIT_CI, step=M)).wait_ci_started_at
        await r.ff(timedelta(hours=1))
        w.github_ok = False
        await r.ff(timedelta(hours=1))
        assert (await r.state()).phase == Phase.AUTH_PARKED_GITHUB
        w.github_ok = True
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(hours=1))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CI_CEILING
        assert state.wait_ci_started_at == started
        carried = [s for s in await r.inputs() if s and s.phase == Phase.WAIT_CI]
        assert len(carried) > 3
        assert {s.wait_ci_started_at for s in carried} == {started}
        [record] = [
            e
            for e in await r.events(EventType.EVENT_TYPE_ACTIVITY_TASK_SCHEDULED)
            if e.activity_task_scheduled_event_attributes.activity_type.name
            == api.WRITE_RECORD
        ]
        parked_after = record.event_time.ToDatetime(UTC) - started
        # Parked at the first poll after AUTH_PARKED (entered at ~2h, left
        # at the ~8h probe); a restarted clock would have parked at ~14h.
        assert timedelta(hours=6) <= parked_after < timedelta(hours=9)
        assert w.calls[api.PROBE_GITHUB] >= 1


async def test_X10_logs_unavailable_edit_proceeds(ts2_env):
    w = World(new_key(), ci=red_first())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=10))
        await r.check(Phase.AWAIT_REVIEW)
        # The workflow hands claude_edit the red run, whose facts (degraded
        # or not) the activity fetches; it never waits on the logs itself.
        first, second = w.claude_jobs
        assert second.ci_run == run_of(w.ref_updates[0]) and first.ci_run is None
