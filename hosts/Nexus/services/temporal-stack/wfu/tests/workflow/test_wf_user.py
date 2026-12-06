"""User rows of design §8.2 on TS2: merges, closes, takeovers, UI cancel,
terminate and reset."""

import asyncio
import uuid
from datetime import timedelta

import pytest
from temporalio.api.common.v1 import WorkflowExecution
from temporalio.api.enums.v1 import EventType
from temporalio.api.workflowservice.v1 import ResetWorkflowExecutionRequest
from temporalio.client import WorkflowExecutionStatus, WorkflowFailureError
from temporalio.exceptions import CancelledError

from wfu import api, errors, timing
from wfu.errors import LintDetails, SessionDetails
from wfu.models import (
    AttemptLog,
    BranchInfo,
    CiFacts,
    CiState,
    CommentKind,
    ParkReason,
    Phase,
    PrInfo,
    PrStatus,
    RecordNote,
    Verdict,
)
from wfu.workflows import Reconcile
from wfu_harness import Run
from wfu_world import Fail, World, ci, new_key, red, red_first, removed, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)
H = timedelta(hours=1)


async def review(r: Run) -> None:
    await r.start()
    await r.until(Phase.AWAIT_REVIEW, step=M)


async def wait_ci(r: Run) -> None:
    await r.start()
    await r.until(Phase.WAIT_CI, step=M)


async def test_U01_merge_in_await_review(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await review(r)
        w.merge()
        await r.check(Phase.DONE, done=True)


async def test_U02_merge_in_wait_ci(ts2_env):
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await wait_ci(r)
        w.merge()
        await r.check(Phase.DONE, done=True)


async def test_U03_close_in_wait_ci_then_restart(ts2_env):
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await wait_ci(r)
        w.close()
        await r.ff(timedelta(minutes=3))
        await r.check(Phase.REJECTED)
        await r.handle().terminate("test: restart")
        await r.start()
        await r.check(Phase.REJECTED)
        assert (
            len(w.claude_jobs) == 1
            and (await r.facts()).activities[api.CLAUDE_EDIT] == 0
        )


async def test_U04_close_then_reopen(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await review(r)
        w.close()
        await r.ff(H)
        await r.check(Phase.REJECTED)
        w.reopen()
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.watch_only
        w.merge()
        await r.check(Phase.DONE, done=True)


async def test_U05_user_fix_mid_wait_ci(ts2_env):
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await wait_ci(r)
        w.user_push()
        await r.ff(timedelta(minutes=3))
        await r.check(Phase.HUMAN_TOOK_OVER)
        w.merge()
        await r.check(Phase.DONE, done=True)
        assert len(w.claude_jobs) == 1


async def test_U06_user_push_during_edit(ts2_env):
    w = World(new_key(), ci=red_first())

    def user_pushes(world, req):
        world.user_push()
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [lambda world, req: removed(world, req), user_pushes]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HUMAN_TOOK_OVER, step=timedelta(minutes=10))
        await r.check(Phase.HUMAN_TOOK_OVER)
        assert len(w.ref_updates) == 1 and w.calls[api.PUSH_BRANCH] == 1


async def test_U06_lease_rejected_before_claude(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(errors.LEASE_REJECTED, non_retryable=True)]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.HUMAN_TOOK_OVER)
        assert w.calls[api.PUSH_BRANCH] == 0


async def test_U07_update_branch(ts2_env):
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await wait_ci(r)
        w.user_push()
        await r.ff(timedelta(minutes=2))
        await r.check(Phase.HUMAN_TOOK_OVER)


@pytest.mark.parametrize("merge", [False, True], ids=["closed", "merged"])
async def test_U08_tag_removed_pr_open(ts2_env, merge):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await review(r)
        w.remove_tag()
        await r.ff(H)
        w.advance_master()
        await r.ff(H)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.KEY_GONE_PR_OPEN
        await r.ff(timedelta(hours=13))
        assert (await r.state()).phase == Phase.NEEDS_HUMAN
        kinds = [c.kind for c in w.comments.values()]
        assert kinds == [CommentKind.KEY_GONE]
        if merge:
            w.merge()
            await r.check(Phase.DONE, done=True)
        else:
            w.close()
            await r.until(Phase.REJECTED)
            await r.check(Phase.REJECTED)
            # Parked with the key gone and no open PR (design §3.2).
            await r.check(Phase.GONE, done=True)


async def test_U09_merge_and_key_gone_same_poll(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await review(r)
        w.remove_tag()
        await r.ff(H)
        assert (await r.state()).gone_seen_on is not None
        w.advance_master()
        w.merge()
        await r.check(Phase.DONE, done=True)
        assert w.comments == {}


async def test_U10_draft_ready_merge(ts2_env):
    w = World(new_key(), ci=ci(CiState.ABNORMAL))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        w.ready()
        await r.ff(timedelta(hours=7))
        assert (await r.check(Phase.AWAIT_REVIEW)).watch_only
        w.merge()
        await r.check(Phase.DONE, done=True)


async def test_U11_close_in_await_review(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await review(r)
        w.close()
        await r.ff(H)
        await r.check(Phase.REJECTED)


async def test_U12_non_bot_commit_in_await_review(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await review(r)
        w.user_push()
        await r.ff(H)
        await r.check(Phase.HUMAN_TOOK_OVER)


async def test_U13_owner_deletes_record(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.NEEDS_HUMAN)
        await r.ff(timedelta(hours=7))
        assert (await r.state()).phase == Phase.NEEDS_HUMAN
        w.record = None
        w.verdict = Verdict.MET
        await r.ff(timedelta(hours=7))
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.attempt == 1 and len(w.claude_jobs) == 1 and w.prs_opened == [100]


async def in_flight(w: World, name: str) -> None:
    started = {api.CLAUDE_EDIT: w.claude_jobs, api.PUSH_BRANCH: w.pushes}[name]
    for _ in range(200):
        if started:
            return
        await asyncio.sleep(0.05)
    raise AssertionError(f"{name} never started")


async def stopped_then_rerun(ts2_env, held: str, stop: str, monkeypatch) -> None:
    """Stop the workflow (``cancel`` or ``terminate``) while ``held`` runs;
    the activity must be cancelled, and a restart must re-derive without
    duplicates."""
    monkeypatch.setattr(timing, "CLAUDE_EDIT_HEARTBEAT", timedelta(seconds=2))
    monkeypatch.setattr(timing, "PUSH_HEARTBEAT", timedelta(seconds=2))
    w = World(new_key())
    w.hold[held] = asyncio.Event()
    async with Run(ts2_env, w) as r:
        await r.start(settle=False)
        await in_flight(w, held)
        if stop == "cancel":
            await r.handle().cancel()
            with pytest.raises(WorkflowFailureError) as err:
                await r.handle().result()
            assert isinstance(err.value.cause, CancelledError)
            assert w.record is not None and w.record.phase == Phase.CANCELLED
            assert w.record.note == RecordNote.CANCELLED
            assert w.record.attempts_counted == 0
            assert await r.sa_state() == Phase.CANCELLED.value
            status = WorkflowExecutionStatus.CANCELED
        else:
            await r.handle().terminate("test: UI terminate")
            assert w.records == []
            status = WorkflowExecutionStatus.TERMINATED
        assert (await r.handle().describe()).status == status
        for _ in range(200):
            if w.cancelled[held]:
                break
            await asyncio.sleep(0.05)
        assert w.cancelled[held] == 1
        await r.replay()
        w.hold[held].set()
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert w.prs_opened == [100] and len(w.ref_updates) == 1
        # The stopped attempt never completed: the restart redoes attempt 1.
        assert w.claude_jobs[-1].attempt == 1


@pytest.mark.parametrize(
    "held", [api.CLAUDE_EDIT, api.PUSH_BRANCH], ids=["edit", "push"]
)
async def test_U14_ui_cancel(ts2_env, held, monkeypatch):
    await stopped_then_rerun(ts2_env, held, "cancel", monkeypatch)


@pytest.mark.parametrize(
    "held", [api.CLAUDE_EDIT, api.PUSH_BRANCH], ids=["edit", "push"]
)
async def test_U16_ui_terminate(ts2_env, held, monkeypatch):
    await stopped_then_rerun(ts2_env, held, "terminate", monkeypatch)


async def reset_to_start_of(r: Run, phase: Phase) -> None:
    """A UI reset to the first workflow task of the run that began in
    ``phase``."""
    runs = await r.histories()
    inputs = await r.inputs()
    [history] = [h for h, s in zip(runs, inputs) if s is not None and s.phase == phase]
    first_task = next(
        e.event_id
        for e in history.events
        if e.event_type == EventType.EVENT_TYPE_WORKFLOW_TASK_COMPLETED
    )
    resp = await r.client.workflow_service.reset_workflow_execution(
        ResetWorkflowExecutionRequest(
            namespace=r.client.namespace,
            workflow_execution=WorkflowExecution(
                workflow_id=r.key.workflow_id, run_id=history.run_id
            ),
            reason="test: UI reset",
            workflow_task_finish_event_id=first_task,
            request_id=str(uuid.uuid4()),
        )
    )
    r.first_run = resp.run_id
    await r.settle()


async def test_U15_ui_reset_before_push(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await review(r)
        await reset_to_start_of(r, Phase.PUSH)
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.pushes) == 2 and w.pushes[0] == w.pushes[1]
        assert len(w.ref_updates) == 1 and w.prs_opened == [100]
        assert len(w.claude_jobs) == 1


async def test_U15_ui_reset_before_edit(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await review(r)
        await reset_to_start_of(r, Phase.EDIT)
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.claude_jobs) == 2
        assert w.pushes[1].start_sha == w.ref_updates[0]
        assert len(w.ref_updates) == 2 and w.prs_opened == [100]


async def test_U06_lease_rejected_at_marker_update(ts2_env):
    w = World(new_key(), ci=red_first())
    w.script[api.OPEN_OR_UPDATE_PR] = [
        # The PR's creation and the marker refresh after it.
        lambda world, key, draft, log: world.open_pr(draft, log),
        lambda world, key, draft, log: world.open_pr(draft, log),
        Fail(errors.LEASE_REJECTED),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HUMAN_TOOK_OVER, step=timedelta(minutes=10))
        await r.check(Phase.HUMAN_TOOK_OVER)
        assert w.records == [] and w.drafts == 0


async def cancel_then_rerun(r: Run, w: World) -> None:
    """Cancel from the UI; the record counts no completed attempt, and the
    restart redoes attempt 1."""
    await r.handle().cancel()
    with pytest.raises(WorkflowFailureError):
        await r.handle().result()
    assert w.record is not None and w.record.phase == Phase.CANCELLED
    assert w.record.attempts_counted == 0
    await r.replay()
    await r.start()
    await r.until(Phase.AWAIT_REVIEW, step=M)
    await r.check(Phase.AWAIT_REVIEW)
    assert w.claude_jobs[-1].attempt == 1


async def test_U14_ui_cancel_in_auth_parked_returning_to_push(ts2_env):
    w = World(new_key())

    def auth_fails(world, req):
        world.github_ok = False
        raise Fail(errors.GITHUB_AUTH_FAILED).error()

    w.script[api.PUSH_BRANCH] = [auth_fails]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.PUSH and state.attempt == 1
        w.github_ok = True
        await cancel_then_rerun(r, w)


async def test_U14_ui_cancel_in_waiting_after_key_gone(ts2_env):
    w = World(new_key())
    present = w.sites

    def owner_removes_tag(world, req):
        world.remove_tag()
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [owner_removes_tag]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.WAITING)
        assert state.attempt == 0
        w.sites = present
        await cancel_then_rerun(r, w)


async def test_U14_ui_cancel_in_waiting_after_condition_flap(ts2_env):
    w = World(new_key())

    def flap(world, req):
        world.verdict = Verdict.PENDING
        raise Fail(errors.CONDITION_NOT_MET).error()

    w.script[api.PUSH_BRANCH] = [flap]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.WAITING)
        assert state.attempt == 0
        w.verdict = Verdict.MET
        await cancel_then_rerun(r, w)


async def reconcile_restart(r: Run, w: World, run: str) -> None:
    """Reconcile starts the key again (it is not running)."""
    await r.client.execute_workflow(
        Reconcile.run, id=f"reconcile-{run}", task_queue=api.TASK_QUEUE
    )
    assert w.started[-1] == w.key
    r.first_run = None
    await r.settle()


async def test_U14_ui_cancel_in_needs_human_at_attempt_3(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(errors.CLAUDE_NO_CHANGE, SessionDetails(1))] * 3
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.NEEDS_HUMAN)
        park = w.record
        await r.handle().cancel()
        with pytest.raises(WorkflowFailureError):
            await r.handle().result()
        # The park record stays: a cancel does not un-park the key.
        assert w.record == park and park is not None
        assert park.phase == Phase.NEEDS_HUMAN
        await reconcile_restart(r, w, "u14-nh")
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        await r.ff(timedelta(days=1))
        await r.check(Phase.NEEDS_HUMAN)
        assert [j.attempt for j in w.claude_jobs] == [1, 2, 3]


async def test_U14_ui_cancel_in_final_at_attempt_3(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "PUSH_HEARTBEAT", timedelta(seconds=2))
    w = World(new_key())
    lint = Fail(errors.LOCAL_LINT_FAILED, LintDetails(CiFacts()))

    def third_lint_then_hold(world, req):
        world.hold[api.PUSH_BRANCH] = asyncio.Event()
        raise lint.error()

    w.script[api.PUSH_BRANCH] = [lint, lint, third_lint_then_hold]
    async with Run(ts2_env, w) as r:
        await r.start(settle=False)
        for _ in range(200):
            if w.entered[api.PUSH_BRANCH]:
                break
            await asyncio.sleep(0.05)
        state = await r.state()
        assert state.phase == Phase.FINAL and state.attempt == 3
        await r.handle().cancel()
        with pytest.raises(WorkflowFailureError):
            await r.handle().result()
        assert w.record is not None and w.record.phase == Phase.CANCELLED
        assert w.record.attempts_counted == 3
        for _ in range(200):
            if w.cancelled[api.PUSH_BRANCH]:
                break
            await asyncio.sleep(0.05)
        assert w.cancelled[api.PUSH_BRANCH] == 1
        w.hold[api.PUSH_BRANCH].set()
        await reconcile_restart(r, w, "u14-final")
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert [j.attempt for j in w.claude_jobs] == [1, 2, 3]
        assert w.ref_updates == [] and w.prs_opened == []


async def test_U05_restart_after_takeover_at_attempt_3(ts2_env):
    w = World(new_key(), ci=red())
    w.pr = PrInfo(100, PrStatus.OPEN, False, sha(9))
    w.log = AttemptLog(3, 3, sha(1))
    w.branch = BranchInfo(w.key.branch, sha(9), sha(1), False)
    w.non_bot_commit = True
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.HUMAN_TOOK_OVER)
        assert w.drafts == 0 and w.comments == {} and w.claude_jobs == []
        w.merge()
        await r.check(Phase.DONE, done=True)


async def test_U09_key_gone_with_pr_then_merged(ts2_env):
    w = World(new_key(), ci=red_first())

    def owner_removes_tag(world, req):
        world.remove_tag()
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        owner_removes_tag,
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.until(Phase.WAITING, step=timedelta(minutes=10))
        assert state.pr == 100
        w.merge()
        w.advance_master()
        await r.check(Phase.DONE, done=True)
        assert w.comments == {} and w.records == []
