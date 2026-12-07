"""Record and reconcile rows of design §8.2 on TS2."""

import asyncio
from datetime import timedelta

import pytest
from temporalio.client import ScheduleOverlapPolicy

from wfu import api, errors, timing
from wfu.models import (
    AttemptLog,
    CiState,
    CiStatus,
    ParkReason,
    Phase,
    PrInfo,
    PrStatus,
    Verdict,
)
from wfu.worker import ensure_schedule
from wfu.workflows import Reconcile
from wfu_harness import Run
from wfu_world import Fail, World, new_key, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

H = timedelta(hours=1)
_reconciles = iter(range(1000))


async def reconcile(r: Run) -> None:
    await r.client.execute_workflow(
        Reconcile.run, id=f"reconcile-{next(_reconciles)}", task_queue=api.TASK_QUEUE
    )


def waiting_world(*others) -> World:
    w = World(new_key(), verdict=Verdict.PENDING, other_keys=list(others))
    return w


async def test_I06_ensure_wait_workflows_twice(ts2_env):
    other = new_key()
    w = waiting_world(other)
    async with Run(ts2_env, w) as r:
        r.extra_ids.append(other.workflow_id)
        await reconcile(r)
        await reconcile(r)
        assert sorted(k.key for k in w.started) == sorted([other.key, w.key.key])
        assert w.calls[api.ENSURE_WAIT_WORKFLOWS] == 2
        await r.settle()
        await r.check(Phase.WAITING)


async def test_I07_schedule_create_then_update(ts2_env, monkeypatch):
    client = ts2_env.client
    await ensure_schedule(client)
    await ensure_schedule(client)
    monkeypatch.setattr(timing, "RECONCILE_INTERVAL", timedelta(hours=6))
    await ensure_schedule(client)
    try:
        desc = await client.get_schedule_handle(api.RECONCILE_SCHEDULE_ID).describe()
        assert [i.every for i in desc.schedule.spec.intervals] == [timedelta(hours=6)]
        assert desc.schedule.policy.overlap == ScheduleOverlapPolicy.SKIP
        assert desc.schedule.action.workflow == api.RECONCILE
        ids = [s.id async for s in await client.list_schedules()]
        assert ids.count(api.RECONCILE_SCHEDULE_ID) == 1
    finally:
        await client.get_schedule_handle(api.RECONCILE_SCHEDULE_ID).delete()


async def test_K01_new_key_started(ts2_env):
    w = waiting_world()
    async with Run(ts2_env, w) as r:
        await reconcile(r)
        assert w.started == [w.key] and w.renders == 1
        await r.settle()
        await r.check(Phase.WAITING)


async def test_K02_running_key_not_duplicated(ts2_env):
    w = waiting_world()
    async with Run(ts2_env, w) as r:
        await r.start()
        await reconcile(r)
        assert w.started == []
        desc = await r.handle().describe()
        assert desc.run_id is not None
        await r.check(Phase.WAITING)


async def test_K03_start_failure_does_not_stop_reconcile(ts2_env):
    w = waiting_world()
    w.script[api.ENSURE_WAIT_WORKFLOWS] = [
        Fail(errors.GITHUB_TRANSIENT, non_retryable=True)
    ]
    async with Run(ts2_env, w) as r:
        await reconcile(r)
        assert w.started == [] and w.renders == 1
        await reconcile(r)
        assert w.started == [w.key] and w.renders == 2


async def test_K06_zero_keys_once(ts2_env):
    w = waiting_world()
    w.script[api.SCAN_MASTER] = [
        lambda world: world.scan(),
        Fail(errors.SUSPICIOUS_SCAN),
        Fail(errors.SUSPICIOUS_SCAN),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.ff(timedelta(hours=13))
        state = await r.check(Phase.WAITING)
        assert state.gone_seen_on is None
        assert w.calls[api.SCAN_MASTER] == 4
        assert (await r.facts()).activities[api.SCAN_MASTER] == 2


@pytest.mark.slow
async def test_K07_scan_fails_for_24h(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "SCAN_MASTER_RETRY_MAX", timedelta(hours=6))
    w = waiting_world()
    w.broken[api.SCAN_MASTER] = Fail(errors.GITHUB_TRANSIENT)
    async with Run(ts2_env, w) as r:
        await r.start(settle=False)
        await r.ff(timedelta(days=2))
        state = await r.check(Phase.WAITING)
        assert state.read_backoff_step >= 1 and state.gone_seen_on is None
        assert w.calls[api.CHECK_CONDITION] == 0
        del w.broken[api.SCAN_MASTER]
        # Past the scan's next retry (≤ 6h) and the first successful
        # iteration, which ends with its 12h±1h poll sleep.
        await r.ff(timedelta(hours=20))
        state = await r.check(Phase.WAITING)
        assert state.read_backoff_step == 0 and w.calls[api.CHECK_CONDITION] >= 1


async def test_K08_tracking_issue_unavailable_on_write(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN)
    w.broken[api.WRITE_RECORD] = Fail(
        errors.TRACKING_ISSUE_UNAVAILABLE, non_retryable=True
    )
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.TRACKING_ISSUE_UNAVAILABLE
        await r.ff(timedelta(hours=7))
        await r.check(Phase.NEEDS_HUMAN)
        assert w.calls[api.FIND_RECORD_FOR_KEY] == 0


async def test_K08_tracking_issue_unavailable_on_read(ts2_env):
    w = World(new_key())
    w.broken[api.FIND_RECORD_FOR_KEY] = Fail(
        errors.TRACKING_ISSUE_UNAVAILABLE, non_retryable=True
    )
    w.broken[api.WRITE_RECORD] = Fail(
        errors.TRACKING_ISSUE_UNAVAILABLE, non_retryable=True
    )
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.TRACKING_ISSUE_UNAVAILABLE
        assert w.claude_jobs == []


async def test_K09_reconcile_scan_fails(ts2_env):
    w = waiting_world()
    w.script[api.SCAN_MASTER] = [Fail(errors.GITHUB_AUTH_FAILED)]
    async with Run(ts2_env, w) as r:
        await reconcile(r)
        assert w.calls[api.ENSURE_WAIT_WORKFLOWS] == 0 and w.renders == 1
        await reconcile(r)
        assert w.started == [w.key] and w.renders == 2


async def test_K09_reconcile_render_fails_after_starts(ts2_env, monkeypatch):
    # Retry backoff runs in real time on TS2: from 10 s, the four waits take
    # 150 s. The row is about what happens once they are spent.
    monkeypatch.setattr(timing, "PR_STATE_RETRY_FIRST", timedelta(seconds=1))
    w = waiting_world()
    w.script[api.RENDER_TRACKING_ISSUE] = [Fail(errors.GITHUB_TRANSIENT)] * 5
    async with Run(ts2_env, w) as r:
        await reconcile(r)
        assert w.started == [w.key] and w.renders == 0
        await reconcile(r)
        assert w.started == [w.key] and w.renders == 1


async def test_K09_reconcile_overlap_skip(ts2_env):
    await ensure_schedule(ts2_env.client)
    handle = ts2_env.client.get_schedule_handle(api.RECONCILE_SCHEDULE_ID)
    try:
        desc = await handle.describe()
        assert desc.schedule.policy.overlap == ScheduleOverlapPolicy.SKIP
    finally:
        await handle.delete()


async def test_K10_merged_bot_pr_tag_still_on_master(ts2_env):
    w = World(new_key())
    w.pr = PrInfo(100, PrStatus.MERGED, False, sha(9))
    w.log = AttemptLog(1, 1, sha(1))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.DONE, done=True)
        await r.start()
        await r.check(Phase.DONE, done=True)
        assert w.claude_jobs == [] and w.ref_updates == []


async def test_K11_restart_after_no_pr_needs_human(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.NEEDS_HUMAN)
        await r.handle().terminate("test: restart")
        w.verdict = Verdict.MET
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_NEEDS_HUMAN
        assert w.claude_jobs == [] and w.calls[api.FIND_RECORD_FOR_KEY] == 1


@pytest.mark.parametrize("attempts", [1, 2, 3])
async def test_K12_adopt_open_pr_red(ts2_env, attempts):
    w = World(new_key())
    w.pr = PrInfo(100, PrStatus.OPEN, False, sha(9))
    w.log = AttemptLog(attempts, attempts, sha(1))
    w.script[api.CI_STATUS] = [CiStatus(CiState.RED, run_id=42)]
    async with Run(ts2_env, w) as r:
        await r.start()
        if attempts < 3:
            await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=1))
            state = await r.check(Phase.AWAIT_REVIEW)
            assert state.attempt == attempts + 1
            [job] = w.claude_jobs
            assert job.attempt == attempts + 1 and job.ci_run == 42
            assert job.base_sha == sha(1)
        else:
            state = await r.check(Phase.NEEDS_HUMAN)
            assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
            assert w.claude_jobs == [] and w.pr.draft


async def test_K09_reconcile_overlap_skipped(ts2_env):
    w = waiting_world()
    w.hold[api.SCAN_MASTER] = asyncio.Event()
    client = ts2_env.client
    await ensure_schedule(client)
    handle = client.get_schedule_handle(api.RECONCILE_SCHEDULE_ID)
    async with Run(ts2_env, w) as r:
        try:
            await handle.trigger()
            for _ in range(200):
                if w.entered[api.SCAN_MASTER]:
                    break
                await asyncio.sleep(0.05)
            assert w.entered[api.SCAN_MASTER] == 1
            await handle.trigger()
            await handle.trigger()
            desc = None
            for _ in range(100):
                desc = await handle.describe()
                if desc.info.num_actions_skipped_overlap >= 2:
                    break
                await asyncio.sleep(0.1)
            assert desc is not None and desc.info.num_actions_skipped_overlap == 2
            assert len(desc.info.running_actions) == 1
            r.extra_ids.append(desc.info.running_actions[0].workflow_id)
            w.hold[api.SCAN_MASTER].set()
            running = client.get_workflow_handle(
                desc.info.running_actions[0].workflow_id
            )
            await asyncio.wait_for(running.result(), 60)
            # One Reconcile ran: one table render, one start.
            assert w.renders == 1 and w.started == [w.key]
        finally:
            await handle.delete()
