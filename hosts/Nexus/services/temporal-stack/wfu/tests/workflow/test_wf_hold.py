"""The hold switch (H rows, beyond design §8.2): while WFU_HOLD_BEFORE_EDIT is
not "0", a key that would edit, push or open a PR is HELD instead, and the
World's claude_edit, push_branch and open_or_update_pr refuse as the real
ones do."""

from dataclasses import replace
from datetime import timedelta

import pytest
from temporalio import activity
from temporalio.client import WorkflowFailureError

from wfu import api, errors, timing
from wfu.errors import LintDetails, SessionDetails
from wfu.models import (
    BranchInfo,
    PrInfo,
    PrStatus,
    RecordNote,
    CiFacts,
    CiState,
    CiStatus,
    CommentKind,
    LastPushable,
    LintFact,
    ParkReason,
    Phase,
    RecordComment,
    RelayHeartbeat,
    Verdict,
    WfuState,
)
from wfu_harness import Run
from wfu_world import Fail, World, new_key, removed, run_of, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)
H = timedelta(hours=1)
POLL = timedelta(hours=13)
"""Longer than POLL_INTERVAL: one of WAITING's checks while held, which run
at HOLD_POLL granularity."""

EFFECTS = (
    api.CLAUDE_EDIT,
    api.PUSH_BRANCH,
    api.OPEN_OR_UPDATE_PR,
    api.CONVERT_TO_DRAFT,
)


def untouched(w: World) -> bool:
    """No effect activity was called, not even one the World refused: the
    workflow's own guard held the key."""
    return not any(w.calls[name] or w.refused[name] for name in EFFECTS)


def held_records(w: World) -> list[RecordComment]:
    return [r for r in w.records if r.phase == Phase.HELD]


async def test_H01_met_and_held(ts2_env):
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        checks = w.calls[api.CHECK_CONDITION]
        await r.ff(timedelta(hours=5))
        state = await r.check(Phase.HELD)
        assert state.park_reason == ParkReason.HELD_BEFORE_EDIT
        # WAITING's cadence counts from the hold's start: no check yet.
        assert w.calls[api.CHECK_CONDITION] == checks
        [record] = held_records(w)
        assert record.park_reason == ParkReason.HELD_BEFORE_EDIT
        assert record.attempts_counted == 0 and w.record == record
        assert untouched(w)
        assert not w.claude_jobs and not w.pushes and not w.prs_opened
        assert w.calls[api.HOLD_BEFORE_EDIT] >= 5


async def test_H02_release_proceeds_with_counts(ts2_env):
    w = World(new_key(), hold_switch=True)
    w.record = RecordComment(w.key, Phase.CANCELLED, 1, 2)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        await r.ff(timedelta(hours=3))
        [record] = held_records(w)
        assert (record.attempts_counted, record.sessions_used) == (1, 2)
        w.hold_switch = False
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert [j.attempt for j in w.claude_jobs] == [2]
        assert state.attempt == 2 and state.sessions_used == 3
        # Release rewrote the record; nothing deleted it.
        assert [r.phase for r in w.records] == [Phase.HELD, Phase.PREPARE]
        w.merge()
        await r.check(Phase.DONE, done=True)
        assert w.record is not None and w.record.phase == Phase.DONE


async def test_H03_held_entering_edit_from_wait_ci(ts2_env):
    w = World(new_key())
    w.script[api.CI_STATUS] = [CiStatus(CiState.CONFLICT, mergeable=False)] * 3
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=M)
        w.hold_switch = True
        w.advance_master(3)
        await r.until(Phase.HELD, step=M)
        await r.ff(timedelta(hours=3))
        state = await r.check(Phase.HELD)
        assert len(w.claude_jobs) == 1 and len(w.ref_updates) == 1
        assert len(w.pushes) == 1 and w.calls[api.CONVERT_TO_DRAFT] == 0
        # EDIT's guard held the key; claude_edit's own refusal was not needed.
        assert not w.refused[api.CLAUDE_EDIT]
        # EDIT(2) had not run: attempt 1 completed.
        [record] = held_records(w)
        assert state.attempt == 2 and record.attempts_counted == 1
        w.hold_switch = False
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        state = await r.check(Phase.AWAIT_REVIEW)
        second = w.claude_jobs[1]
        assert len(w.claude_jobs) == 2 and second.attempt == 2 and second.fresh_base
        assert state.attempt == 2 and state.sessions_used == 2
        assert w.prs_opened == [100]


async def test_H03_held_entering_push(ts2_env):
    w = World(new_key())

    def edit_then_hold(world, req):
        world.hold_switch = True
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [edit_then_hold]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        state = await r.check(Phase.HELD)
        assert len(w.claude_jobs) == 1 and not w.pushes
        assert not w.refused[api.PUSH_BRANCH] and not w.calls[api.OPEN_OR_UPDATE_PR]
        [record] = held_records(w)
        assert state.attempt == 1 and record.attempts_counted == 0
        assert record.sessions_used == 1 and state.pending_push is not None
        w.hold_switch = False
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        state = await r.check(Phase.AWAIT_REVIEW)
        # Release returned to PUSH with the held patch: no second session.
        assert [j.attempt for j in w.claude_jobs] == [1]
        assert state.attempt == 1 and state.sessions_used == 1
        assert len(w.pushes) == 1 and w.prs_opened == [100]


async def test_H04_held_key_gone(ts2_env):
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        w.remove_tag()
        await r.ff(POLL)
        assert (await r.state()).phase == Phase.HELD
        w.advance_master()
        await r.ff(POLL)
        await r.check(Phase.GONE, done=True)
        assert w.record is not None and w.record.phase == Phase.GONE
        assert w.record.park_reason is None
        assert untouched(w)


async def test_H04_held_condition_regresses(ts2_env):
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        w.verdict = Verdict.PENDING
        await r.ff(POLL)
        await r.check(Phase.WAITING)
        assert [r.phase for r in w.records] == [Phase.HELD, Phase.WAITING]
        assert w.record is not None and w.record.park_reason is None
        assert untouched(w)


async def test_H06_can_while_held(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CAN_TEST_ITERATIONS", 1)
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        for _ in range(4):
            await r.ff(H)
        state = await r.check(Phase.HELD)
        held = [s for s in await r.inputs() if s is not None and s.phase == Phase.HELD]
        assert len(held) >= 4 and all(s == held[-1] for s in held[1:])
        assert held[-1] == state
        assert state.pending_record is None and state.record_written
        assert w.calls[api.WRITE_RECORD] == 1
        w.hold_switch = False
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.attempt == 1 and state.sessions_used == 1
        assert len(held_records(w)) == 1


@pytest.mark.slow
async def test_H07_held_at_prepare_keeps_its_open_pr(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        w.hold_switch = True
        # The carried PR is not the key's: AWAIT_REVIEW re-derives at PREPARE.
        assert w.pr is not None
        w.pr = replace(w.pr, number=101)
        await r.until(Phase.HELD, step=timedelta(minutes=30))
        state = await r.check(Phase.HELD)
        assert state.pr == 101
        w.remove_tag()
        await r.ff(POLL)
        w.advance_master()
        await r.ff(POLL)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.KEY_GONE_PR_OPEN
        assert [c.kind for c in w.comments.values()] == [CommentKind.KEY_GONE]


async def test_H08_failed_switch_read_never_proceeds(ts2_env):
    w = World(new_key(), hold_switch=True)
    w.broken[api.HOLD_BEFORE_EDIT] = Fail("EnvUnreadable")
    async with Run(ts2_env, w) as r:
        await r.start()
        for _ in range(6):
            await r.ff(H)
        await r.check(Phase.PREPARE)
        assert w.calls[api.HOLD_BEFORE_EDIT] > 5
        assert untouched(w)
        assert not w.records
        del w.broken[api.HOLD_BEFORE_EDIT]
        await r.until(Phase.HELD, step=timedelta(minutes=30))
        await r.check(Phase.HELD)
        assert untouched(w)


async def test_H09_held_entering_final(ts2_env):
    def red_then_hold(world, head):
        if len(world.ref_updates) == timing.MAX_ATTEMPTS:
            world.hold_switch = True
        return CiStatus(CiState.RED, run_id=run_of(head))

    w = World(new_key(), ci=red_then_hold)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=timedelta(minutes=10))
        state = await r.check(Phase.HELD)
        assert state.attempt == timing.MAX_ATTEMPTS
        assert w.calls[api.CONVERT_TO_DRAFT] == 0 and not w.comments
        [record] = held_records(w)
        assert record.attempts_counted == timing.MAX_ATTEMPTS
        w.hold_switch = False
        await r.until(Phase.NEEDS_HUMAN, step=M, limit=120)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert len(w.claude_jobs) == timing.MAX_ATTEMPTS and w.drafts == 1


async def test_H10_parked_record_is_not_held(ts2_env):
    w = World(new_key(), hold_switch=True)
    w.record = RecordComment(
        w.key, Phase.NEEDS_HUMAN, 1, 2, ParkReason.ATTEMPTS_EXHAUSTED
    )
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert w.calls[api.HOLD_BEFORE_EDIT] == 0 and not w.records


FACTS = CiFacts(lint=[LintFact("nixfmt", "not formatted", "hosts/a.nix:1:1")])


def lint() -> Fail:
    return Fail(errors.LOCAL_LINT_FAILED, LintDetails(FACTS))


async def test_H08_failed_switch_read_in_held_does_not_release(ts2_env):
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        w.hold_switch = False
        w.broken[api.HOLD_BEFORE_EDIT] = Fail("EnvUnreadable")
        for _ in range(6):
            await r.ff(H)
        await r.check(Phase.HELD)
        assert untouched(w)
        assert [r.phase for r in w.records] == [Phase.HELD]


async def test_H12_switch_on_while_claude_edit_retries(ts2_env):
    w = World(new_key())

    def fail_and_switch_on(world, req):
        world.hold_switch = True
        # As the relay: the retry's refusal reports this session.
        activity.heartbeat(RelayHeartbeat(1, 1, 0))
        raise Fail(errors.RUNNER_FAILED, SessionDetails(1)).error()

    w.script[api.CLAUDE_EDIT] = [fail_and_switch_on]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M, limit=120)
        state = await r.check(Phase.HELD)
        assert len(w.claude_jobs) == 1 and w.refused[api.CLAUDE_EDIT] == 1
        assert state.held_from == Phase.EDIT and state.sessions_used == 1
        assert not w.pushes and not w.prs_opened


async def test_H13_switch_on_while_push_branch_retries(ts2_env):
    w = World(new_key())

    def fail_and_switch_on(world, req):
        world.hold_switch = True
        raise Fail(errors.GITHUB_TRANSIENT).error()

    w.script[api.PUSH_BRANCH] = [fail_and_switch_on]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M, limit=120)
        state = await r.check(Phase.HELD)
        assert (w.ref_updates, w.prs_opened) == ([], [])
        assert w.refused[api.PUSH_BRANCH] == 1 and state.held_from == Phase.PUSH
        w.hold_switch = False
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        assert len(w.claude_jobs) == 1 and len(w.ref_updates) == 1
        assert w.prs_opened == [100]


async def test_H14_existing_pr_marker_not_updated_while_held(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=M)
        w.hold_switch = True
        log = w.log
        # WAIT_CI's green marker update is refused and dropped, best-effort.
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        await r.check(Phase.AWAIT_REVIEW)
        assert w.refused[api.OPEN_OR_UPDATE_PR] == 1 and w.log == log


async def test_H15_final_held_keeps_last_pushable(ts2_env):
    w = World(new_key())

    def lint_and_switch_on(world, req):
        world.hold_switch = True
        raise lint().error()

    w.script[api.PUSH_BRANCH] = [lint(), lint(), lint_and_switch_on]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M, limit=120)
        state = await r.check(Phase.HELD)
        assert len(w.claude_jobs) == 3 and not w.ref_updates
        assert state.held_from == Phase.FINAL and state.last_pushable is not None
        w.hold_switch = False
        state = await r.until(Phase.NEEDS_HUMAN, step=M, limit=180)
        phases = [r.phase for r in w.records]
        assert phases == [Phase.HELD, Phase.FINAL, Phase.NEEDS_HUMAN], phases
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert w.pr is not None and w.pr.draft and len(w.ref_updates) == 1
        assert len(w.claude_jobs) == 3


async def test_H16_bot_branch_not_adopted_while_held(ts2_env):
    w = World(new_key(), hold_switch=True)
    w.branch = BranchInfo(w.key.branch, sha(0xB07), sha(1), True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        await r.ff(timedelta(hours=3))
        await r.check(Phase.HELD)
        assert untouched(w) and w.prs_opened == []


async def test_H17_carried_final_pushes_nothing_while_held(ts2_env):
    w = World(new_key(), hold_switch=True)
    carried = WfuState(
        w.key,
        phase=Phase.FINAL,
        attempt=3,
        base_sha=sha(1),
        last_pushable=LastPushable("job", sha(1), "-x\n", "msg"),
    )
    async with Run(ts2_env, w) as r:
        await r.start(carried)
        await r.until(Phase.HELD, step=M)
        await r.check(Phase.HELD)
        assert untouched(w)


async def test_H19_refused_pr_open_after_push(ts2_env):
    w = World(new_key())

    def push_then_hold(world, req):
        result = world.push(req)
        world.hold_switch = True
        return result

    w.script[api.PUSH_BRANCH] = [push_then_hold]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        state = await r.check(Phase.HELD)
        assert state.held_from == Phase.PUSH and state.pending_push is not None
        assert len(w.ref_updates) == 1 and w.prs_opened == []
        assert w.refused[api.OPEN_OR_UPDATE_PR] == 1
        w.hold_switch = False
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        state = await r.check(Phase.AWAIT_REVIEW)
        # The release re-pushed the same commit and opened the PR.
        assert len(w.claude_jobs) == 1 and state.sessions_used == 1
        assert len(w.ref_updates) == 1 and w.prs_opened == [100]


@pytest.mark.parametrize(
    ("status", "end"),
    [(PrStatus.MERGED, Phase.DONE), (PrStatus.CLOSED, Phase.REJECTED)],
)
async def test_H20_ended_pr_settles_before_the_hold(ts2_env, status, end):
    w = World(new_key(), hold_switch=True)
    w.pr = PrInfo(100, status, False, sha(9))
    w.branch = BranchInfo(w.key.branch, sha(9), sha(1), True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(end, step=M)
        await r.check(end, done=end == Phase.DONE)
        assert w.calls[api.HOLD_BEFORE_EDIT] == 0 and not held_records(w)


async def test_H21_held_reason_restored_after_unavailable_issue(ts2_env):
    w = World(new_key(), hold_switch=True)
    w.script[api.WRITE_RECORD] = [
        Fail(errors.TRACKING_ISSUE_UNAVAILABLE, non_retryable=True)
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        assert (await r.state()).park_reason == ParkReason.TRACKING_ISSUE_UNAVAILABLE
        await r.ff(timedelta(hours=2))
        state = await r.check(Phase.HELD)
        assert state.park_reason == ParkReason.HELD_BEFORE_EDIT
        assert state.pending_record is None and len(held_records(w)) == 1


async def cancelled(r: Run) -> None:
    await r.handle().cancel()
    with pytest.raises(WorkflowFailureError):
        await r.handle().result()


async def test_H22_cancel_while_held(ts2_env):
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        await cancelled(r)
        assert w.record is not None and w.record.phase == Phase.CANCELLED
        assert w.record.note == RecordNote.CANCELLED and w.record.park_reason is None


async def test_H22_cancel_while_auth_parked_from_held(ts2_env):
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        w.github_ok = False
        await r.ff(POLL)
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.HELD
        w.github_ok = True
        await cancelled(r)
        assert w.record is not None and w.record.phase == Phase.CANCELLED
        assert w.record.park_reason is None


async def test_H23_release_rewrite_auth_failure_auth_parks(ts2_env):
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        w.github_ok = False
        w.hold_switch = False
        await r.ff(H)
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.HELD
        assert state.park_reason == ParkReason.HELD_BEFORE_EDIT
        w.github_ok = True
        await r.until(Phase.AWAIT_REVIEW, step=H)
        await r.check(Phase.AWAIT_REVIEW)
        assert [r.phase for r in w.records] == [Phase.HELD, Phase.PREPARE]


async def test_H24_stale_held_record_rewritten_at_prepare(ts2_env):
    w = World(new_key())
    w.record = RecordComment(w.key, Phase.HELD, 0, 1, ParkReason.HELD_BEFORE_EDIT)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        [rewrite] = w.records
        assert rewrite.phase == Phase.PREPARE and rewrite.park_reason is None
        assert (rewrite.attempts_counted, rewrite.sessions_used) == (0, 1)
        assert state.sessions_used == 2


async def test_H25_prepare_rewrite_unavailable_is_not_a_park(ts2_env):
    w = World(new_key())
    w.record = RecordComment(w.key, Phase.HELD, 0, 1, ParkReason.HELD_BEFORE_EDIT)
    w.script[api.WRITE_RECORD] = [
        Fail(errors.TRACKING_ISSUE_UNAVAILABLE, non_retryable=True)
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.park_reason is None
        assert w.log is not None and w.log.park_reason is None
        # The rewrite stays pending for a later write.
        assert state.pending_record is not None
        assert state.pending_record.phase == Phase.PREPARE


async def test_H26_release_rewrite_unavailable_stays_pending(ts2_env):
    w = World(new_key())

    def edit_then_hold(world, req):
        world.hold_switch = True
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [edit_then_hold]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        await r.ff(timedelta(hours=2))
        assert len(held_records(w)) == 1
        w.script[api.WRITE_RECORD] = [
            Fail(errors.TRACKING_ISSUE_UNAVAILABLE, non_retryable=True)
        ]
        w.hold_switch = False
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.pending_record is not None
        assert state.pending_record.phase == Phase.PUSH
        assert state.park_reason is None and w.prs_opened == [100]


@pytest.mark.slow
@pytest.mark.parametrize(
    "failure",
    [
        Fail("PrStateDown"),
        Fail(errors.GITHUB_AUTH_FAILED, non_retryable=True),
    ],
    ids=["transient", "auth"],
)
async def test_H27_held_reason_kept_when_gone_read_fails(ts2_env, failure):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        w.hold_switch = True
        assert w.pr is not None
        w.pr = replace(w.pr, number=101)
        await r.until(Phase.HELD, step=timedelta(minutes=30))
        w.remove_tag()
        await r.ff(POLL)
        w.advance_master()
        w.broken[api.PR_STATE] = failure
        await r.ff(POLL)
        await r.ff(2 * H)
        state = await r.state()
        held = Phase.HELD in (state.phase, state.auth_return_phase)
        assert held and state.park_reason == ParkReason.HELD_BEFORE_EDIT, state
