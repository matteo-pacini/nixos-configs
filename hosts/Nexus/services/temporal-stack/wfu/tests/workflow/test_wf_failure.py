"""Generic failure rule (F01, F02) and round-5 rows (Z01-Z06) on TS2."""

from datetime import UTC, datetime, timedelta

import pytest

from wfu import api, errors
from wfu.models import (
    AttemptLog,
    BranchInfo,
    CiState,
    CiStatus,
    ParkReason,
    Phase,
    PrInfo,
    PrState,
    PrStatus,
    Verdict,
)
from wfu.errors import PolicyDetails
from wfu.workflows import Reconcile
from wfu_harness import Run
from wfu_world import Fail, World, ci, new_key, red_first, removed, run_of, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)
H = timedelta(hours=1)
TRANSIENT = Fail(errors.GITHUB_TRANSIENT)


@pytest.mark.parametrize("name", [api.PUSH_BRANCH, api.OPEN_OR_UPDATE_PR])
async def test_F01_retries_exhausted_push_or_pr(ts2_env, name):
    w = World(new_key())
    w.broken[name] = TRANSIENT
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        # The park is committed first; let its side effects' retries finish.
        await r.ff(H)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.SIDE_EFFECT_FAILED
        assert (
            w.record is not None
            and w.record.park_reason == ParkReason.SIDE_EFFECT_FAILED
        )
        assert w.calls[name] == 5


async def test_F01_retries_exhausted_comment(ts2_env):
    w = World(new_key(), ci=ci(CiState.ABNORMAL))
    w.broken[api.COMMENT] = TRANSIENT
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        # The park is committed first; let its side effects' retries finish.
        await r.ff(H)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CI_ABNORMAL
        assert w.calls[api.COMMENT] == 5 and w.record is not None


async def test_F01_retries_exhausted_write_record(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN)
    w.broken[api.WRITE_RECORD] = TRANSIENT
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        # The park is committed first; let its side effects' retries finish.
        await r.ff(H)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_NEEDS_HUMAN
        assert w.calls[api.WRITE_RECORD] == 5 and not state.record_written
        # The parked poll retries the record; an unwritten record never reads
        # as the owner deleting it (U13), even with the condition met now.
        del w.broken[api.WRITE_RECORD]
        w.verdict = Verdict.MET
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.record_written and w.record is not None
        assert w.record.park_reason == ParkReason.CONDITION_NEEDS_HUMAN
        await r.ff(timedelta(hours=7))
        await r.check(Phase.NEEDS_HUMAN)
        # One owner-deletion check per poll once the record exists.
        assert w.claude_jobs == [] and w.calls[api.FIND_RECORD_FOR_KEY] == 2


async def test_F01_retries_exhausted_convert_to_draft(ts2_env):
    w = World(new_key(), ci=ci(CiState.NO_RUN))
    w.broken[api.CONVERT_TO_DRAFT] = TRANSIENT
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        # The park is committed first; let its side effects' retries finish.
        await r.ff(H)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CI_NO_RUN
        assert w.calls[api.CONVERT_TO_DRAFT] == 5


@pytest.mark.parametrize("name", [api.PR_STATE, api.CI_STATUS])
async def test_F02_retries_exhausted_read_in_wait_ci(ts2_env, name):
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await r.start()
        started = (await r.until(Phase.WAIT_CI, step=M)).wait_ci_started_at
        w.broken[name] = TRANSIENT
        await r.ff(timedelta(hours=2))
        state = await r.check(Phase.WAIT_CI)
        assert state.read_backoff_step >= 2 and state.wait_ci_started_at == started
        del w.broken[name]
        w.ci = ci(CiState.GREEN)
        await r.until(Phase.AWAIT_REVIEW, step=H)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.read_backoff_step == 0
        backoffs = [t for t in (await r.facts()).timers if t >= timedelta(minutes=30)]
        assert backoffs[:2] == [timedelta(minutes=30), H]


async def test_F02_retries_exhausted_find_record(ts2_env):
    w = World(new_key())
    w.broken[api.FIND_RECORD_FOR_KEY] = TRANSIENT
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.ff(H)
        state = await r.check(Phase.PREPARE)
        assert state.read_backoff_step >= 1 and w.claude_jobs == []
        del w.broken[api.FIND_RECORD_FOR_KEY]
        await r.until(Phase.AWAIT_REVIEW, step=H)
        assert len(w.claude_jobs) == 1


@pytest.mark.parametrize("merge", [True, False], ids=["merged", "closed"])
async def test_Z01_pr_closed_at_push(ts2_env, merge):
    w = World(new_key(), ci=red_first())

    def decided_and_branch_deleted(world, req):
        outcome = removed(world, req)
        open_pr = world.pr
        world.merge() if merge else world.close()
        world.delete_branch()
        # The post-EDIT pr_state still saw the PR open.
        world.script[api.PR_STATE] = [PrState(open_pr)]
        return outcome

    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        decided_and_branch_deleted,
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        if merge:
            await r.check(Phase.DONE, done=True)
        else:
            await r.until(Phase.REJECTED, step=timedelta(minutes=10))
            await r.check(Phase.REJECTED)
        assert w.calls[api.PUSH_BRANCH] == 2 and len(w.ref_updates) == 1
        assert w.branch is None


async def test_Z02_parked_without_pr_tag_removed(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.NEEDS_HUMAN)
        w.remove_tag()
        await r.ff(timedelta(hours=7))
        assert (await r.state()).phase == Phase.NEEDS_HUMAN
        w.advance_master()
        await r.check(Phase.GONE, done=True)


async def test_Z03_restart_finds_draft_needs_human(ts2_env):
    w = World(new_key(), ci=red_first())
    w.script[api.PUSH_BRANCH] = [
        lambda world, req: world.push(req),
        Fail(errors.POLICY_VIOLATION, PolicyDetails(["new_lines"], ["a.nix"])),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(minutes=10))
        assert w.pr is not None and w.pr.draft and w.log is not None
        assert w.log.park_reason is None
        await r.handle().terminate("test: UI terminate")
        await r.client.execute_workflow(
            Reconcile.run, id="reconcile-z03", task_queue=api.TASK_QUEUE
        )
        assert w.started == [w.key]
        r.first_run = None
        await r.settle()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.POLICY_VIOLATION
        assert len(w.claude_jobs) == 2 and len(w.ref_updates) == 1


@pytest.mark.parametrize("green", [True, False], ids=["green", "pending"])
async def test_Z04_prepare_adopts_open_pr(ts2_env, green):
    w = World(new_key())
    w.pr = PrInfo(100, PrStatus.OPEN, False, sha(9))
    pushed = datetime.now(UTC) - timedelta(hours=1)
    w.log = AttemptLog(
        1, 1, sha(1), wait_ci_started_at=pushed, await_review_started_at=pushed
    )
    w.ci = ci(CiState.GREEN if green else CiState.PENDING)
    async with Run(ts2_env, w) as r:
        await r.start()
        if green:
            state = await r.check(Phase.AWAIT_REVIEW)
            assert state.await_review_started_at == pushed
        else:
            state = await r.check(Phase.WAIT_CI)
            assert state.wait_ci_started_at == pushed
        assert state.pr == 100 and state.last_pushed_sha == sha(9)
        assert w.claude_jobs == [] and w.prs_opened == []


@pytest.mark.parametrize("merge", [True, False], ids=["merged", "closed"])
async def test_Z05_pr_decided_before_claude_edit(ts2_env, merge):
    w = World(new_key())

    def red_then_decided(world, head):
        if world.calls[api.CI_STATUS] == 2:
            world.merge() if merge else world.close()
        return CiStatus(CiState.RED, run_id=run_of(head))

    w.ci = red_then_decided
    async with Run(ts2_env, w) as r:
        await r.start()
        if merge:
            await r.check(Phase.DONE, done=True)
        else:
            await r.until(Phase.REJECTED, step=timedelta(minutes=10))
            await r.check(Phase.REJECTED)
        assert len(w.claude_jobs) == 1
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 1


async def test_Z06_legitimate_large_tag_drop(ts2_env):
    w = World(new_key(), verdict=Verdict.PENDING)

    def accepted_on_second_sha(world):
        world.advance_master()
        return world.scan()

    async with Run(ts2_env, w) as r:
        await r.start()
        w.remove_tag()
        w.script[api.SCAN_MASTER] = [
            Fail(errors.SUSPICIOUS_SCAN),
            accepted_on_second_sha,
        ]
        # The poll comes up to POLL_INTERVAL + POLL_JITTER (13h) after the
        # start, and the scan's retry after SuspiciousScan comes later still;
        # the next poll is at least 11h after that.
        await r.ff(timedelta(hours=14))
        state = await r.check(Phase.WAITING)
        assert state.gone_seen_on == sha(w.master)
        w.advance_master()
        await r.check(Phase.GONE, done=True)


async def test_F02_pr_state_fails_in_push(ts2_env):
    w = World(new_key(), ci=red_first())

    def edit_then_pr_state_breaks(world, req):
        world.broken[api.PR_STATE] = TRANSIENT
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        edit_then_pr_state_breaks,
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.PUSH, step=timedelta(minutes=10))
        await r.ff(H)
        state = await r.check(Phase.PUSH)
        assert state.pending_push is not None and state.read_backoff_step >= 1
        held = state.pending_push
        del w.broken[api.PR_STATE]
        await r.until(Phase.AWAIT_REVIEW, step=H)
        await r.check(Phase.AWAIT_REVIEW)
        assert [j.attempt for j in w.claude_jobs] == [1, 2]
        assert w.pushes[-1] == held and len(w.ref_updates) == 2


async def test_F02_backoff_grows_in_prepare(ts2_env):
    w = World(new_key())
    w.pr = PrInfo(100, PrStatus.OPEN, False, sha(9))
    w.log = AttemptLog(1, 1, sha(1))
    w.broken[api.CI_STATUS] = TRANSIENT
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.ff(timedelta(hours=5))
        state = await r.check(Phase.PREPARE)
        assert state.read_backoff_step >= 3
        backoffs = [t for t in (await r.facts()).timers if t >= timedelta(minutes=30)]
        assert backoffs[:3] == [timedelta(minutes=30), H, 2 * H]


async def test_Z01_pr_closed_at_marker_update(ts2_env):
    w = World(new_key(), ci=red_first())
    w.script[api.OPEN_OR_UPDATE_PR] = [
        # The PR's creation and the marker refresh after it.
        lambda world, key, draft, log: world.open_pr(draft, log),
        lambda world, key, draft, log: world.open_pr(draft, log),
        Fail(errors.PR_CLOSED, errors.PrClosedDetails(False)),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.REJECTED, step=timedelta(minutes=10))
        await r.check(Phase.REJECTED)
        assert w.records == [] and w.drafts == 0 and len(w.ref_updates) == 2


async def test_Z03_draft_pr_without_record(ts2_env):
    w = World(new_key(), ci=red_first())
    w.pr = PrInfo(100, PrStatus.OPEN, True, sha(9))
    w.log = AttemptLog(1, 1, sha(1))
    w.branch = BranchInfo(w.key.branch, sha(9), sha(1), True)
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ADOPTED_DRAFT and state.pr == 100
        assert w.claude_jobs == [] and w.record is not None and w.comments == {}
