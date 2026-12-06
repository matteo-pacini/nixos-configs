"""The fast-path rows (ⓕ) and R19 on TS1, the Java test server.

Worker restarts need ``max_cached_workflows=0`` there (the sticky queue of a
stopped worker deadlocks its clock).
"""

from datetime import timedelta

import pytest
from temporalio import activity

from wfu import api, errors
from wfu.errors import UsageLimitDetails
from wfu.models import Phase
from wfu_crash import PHASES, run_scenario, short_activity_timeouts
from wfu_harness import Run
from wfu_world import Fail, World, new_key

pytestmark = [pytest.mark.ts1, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)


async def test_C01_merged_met_first_poll(ts1_env):
    w = World(new_key())
    async with Run(ts1_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        w.merge()
        await r.check(Phase.DONE, done=True)
        assert len(w.claude_jobs) == 1 and w.prs_opened == [100]


async def test_A01_usage_limit_with_reset(ts1_env):
    def limit(world, req):
        reset = activity.info().current_attempt_scheduled_time + timedelta(hours=5)
        raise Fail(errors.CLAUDE_USAGE_LIMIT, UsageLimitDetails(0, reset)).error()

    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [limit]
    async with Run(ts1_env, w) as r:
        await r.start()
        assert (await r.check(Phase.EDIT)).pending_reset_at is not None
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(hours=1))
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.sessions_used == 1 and [j.attempt for j in w.claude_jobs] == [1, 1]


async def test_P01_first_push(ts1_env):
    w = World(new_key())
    async with Run(ts1_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert w.pr is not None and not w.pr.draft and len(w.ref_updates) == 1


async def test_X01_green(ts1_env):
    w = World(new_key())
    async with Run(ts1_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)


async def worker_crash(r: Run) -> None:
    await r.restart_workers()


@pytest.mark.parametrize("phase", PHASES)
async def test_R19_worker_crash_java_server(ts1_env, phase, monkeypatch):
    short_activity_timeouts(monkeypatch)
    await run_scenario(
        phase, ts1_env, worker_crash, M, monkeypatch, max_cached=0
    )
