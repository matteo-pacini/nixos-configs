"""Continue-as-new driven by the server's suggestion alone, as in production
(``CAN_TEST_ITERATIONS`` unset), on a TS2 server whose suggestion limit is
low enough to reach within one phase."""

from collections.abc import AsyncIterator
from datetime import timedelta

import pytest
import pytest_asyncio
from temporalio import activity
from temporalio.testing import WorkflowEnvironment

from wfu import api, errors, timing
from wfu.errors import UsageLimitDetails
from wfu.models import Phase
from wfu_harness import Run, ts2
from wfu_world import Fail, World, new_key

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]


@pytest_asyncio.fixture(scope="module", loop_scope="module")
async def suggesting_env() -> AsyncIterator[WorkflowEnvironment]:
    async with ts2(suggest_can=10) as env:
        yield env


async def test_A03_weekly_limit_across_suggested_can(suggesting_env):
    assert timing.CAN_TEST_ITERATIONS is None
    w = World(new_key())

    def weekly_limit(world, req):
        reset = activity.info().current_attempt_scheduled_time + timedelta(days=6)
        raise Fail(errors.CLAUDE_USAGE_LIMIT, UsageLimitDetails(0, reset)).error()

    w.script[api.CLAUDE_EDIT] = [weekly_limit]
    async with Run(suggesting_env, w) as r:
        await r.start()
        state = await r.check(Phase.EDIT)
        # The EDIT run that hit the limit continued as new on the server's
        # suggestion, carrying the reset time.
        edit_runs = [s for s in await r.inputs() if s and s.phase == Phase.EDIT]
        assert edit_runs[-1].pending_reset_at == state.pending_reset_at
        assert state.pending_reset_at is not None
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(days=1))
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.claude_jobs) == 2
