"""Rows for the second skeptic round on TS2: the marker log, the WAIT_CI
clock at PR creation, final-push flaps, restarts of pending parks, adoption
without a base, invalid requests, notices after a decision, and closing
records."""

import asyncio
from dataclasses import replace
from datetime import timedelta

import pytest

from wfu import api, errors, timing
from wfu.errors import LintDetails, SessionDetails
from wfu.models import (
    CiFacts,
    CiState,
    CiStatus,
    ClaudeOutcome,
    ClaudeStatus,
    ParkReason,
    Phase,
    PrInfo,
    PrStatus,
    RecordNote,
    Verdict,
    WfuState,
)
from wfu.worker import ensure_schedule
from wfu.workflows import NOTES_MAX, Reconcile, attempt_notes
from wfu_harness import Run
from wfu_world import Fail, World, ci, new_key, red_first, removed, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)
H = timedelta(hours=1)
LINT = Fail(errors.LOCAL_LINT_FAILED, LintDetails(CiFacts()))
_runs = iter(range(1000))


async def restart(r: Run) -> None:
    """Terminate, then let Reconcile start the key again."""
    await r.handle().terminate("test: restart")
    await r.client.execute_workflow(
        Reconcile.run, id=f"reconcile-r2-{next(_runs)}", task_queue=api.TASK_QUEUE
    )
    r.first_run = None
    await r.settle()


def auth_dies(world, *args):
    world.github_ok = False
    raise Fail(errors.GITHUB_AUTH_FAILED).error()


def hold_next(name: str, then: Fail):
    """Fail this call with ``then``, and hold the next call of ``name``."""

    def fail(world, *args):
        world.hold[name] = asyncio.Event()
        raise then.error()

    return fail


async def advance_until_held(r: Run, w: World, name: str) -> None:
    """Fast-forward in 5-minute steps until a held ``name`` starts; the step
    in which it starts never settles, so it is abandoned then."""
    for _ in range(30):
        step = asyncio.ensure_future(r.ff(timedelta(minutes=5)))
        while not step.done():
            if w.entered[name]:
                step.cancel()
                return
            await asyncio.sleep(0.05)
        step.result()
    raise AssertionError(f"{name} never started")


async def test_P03_restart_after_no_change_keeps_attempts(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CLAUDE_EDIT_HEARTBEAT", timedelta(seconds=2))
    w = World(new_key(), ci=red_first())
    no_change = Fail(errors.CLAUDE_NO_CHANGE, SessionDetails(1))
    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        hold_next(api.CLAUDE_EDIT, no_change),
    ]
    async with Run(ts2_env, w) as r:
        await r.start(settle=False)
        await advance_until_held(r, w, api.CLAUDE_EDIT)
        # Attempt 3 is in flight; the marker records attempt 2, which
        # counted and pushed nothing.
        assert w.log is not None and w.log.attempts == 2 and w.log.sessions_used == 2
        w.hold[api.CLAUDE_EDIT].set()
        await restart(r)
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert [j.attempt for j in w.claude_jobs][-1] == 3
        assert state.sessions_used == 3


async def test_K12_restart_after_lint_fail_keeps_attempts(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CLAUDE_EDIT_HEARTBEAT", timedelta(seconds=2))
    w = World(new_key(), ci=red_first())
    w.script[api.PUSH_BRANCH] = [
        lambda world, req: world.push(req),
        hold_next(api.CLAUDE_EDIT, LINT),
    ]
    async with Run(ts2_env, w) as r:
        await r.start(settle=False)
        await advance_until_held(r, w, api.CLAUDE_EDIT)
        assert w.log is not None and w.log.attempts == 2
        w.hold[api.CLAUDE_EDIT].set()
        await restart(r)
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert [j.attempt for j in w.claude_jobs][-1] == 3


async def test_Z04_restart_in_await_review_from_real_flow(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        before = await r.until(Phase.AWAIT_REVIEW, step=M)
        assert w.log is not None
        assert w.log.await_review_started_at == before.await_review_started_at
        await r.ff(timedelta(hours=5))
        await restart(r)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.await_review_started_at == before.await_review_started_at
        assert state.wait_ci_started_at == before.wait_ci_started_at
        assert len(w.claude_jobs) == 1 and w.prs_opened == [100]


async def test_N05_restart_keeps_the_review_clock(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "AWAIT_REVIEW_POLL", timedelta(hours=12))
    monkeypatch.setattr(timing, "AWAIT_REVIEW_FAST_FOR", timedelta(days=2))
    monkeypatch.setattr(timing, "AWAIT_REVIEW_SLOW_POLL", timedelta(days=1))
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        start = (await r.until(Phase.AWAIT_REVIEW, step=M)).await_review_started_at
        await r.ff(timedelta(days=1, hours=13))
        await restart(r)
        assert (await r.state()).await_review_started_at == start
        # TS2 gives every workflow its own clock, and the restarted one's
        # starts behind the carried start: advance past start + 2d on it.
        for _ in range(6):
            await r.ff(timedelta(hours=12))
        await r.check(Phase.AWAIT_REVIEW)
        # Past start + 2d (not restart + 2d) the restarted run polls daily.
        timers = [t for t in (await r.facts()).timers if t >= timedelta(hours=12)]
        assert timedelta(days=1) in timers


async def test_X04_pr_creation_delayed_by_transients(ts2_env):
    w = World(new_key())
    slow = Fail(errors.GITHUB_TRANSIENT, next_retry_delay=timedelta(minutes=4))
    w.script[api.OPEN_OR_UPDATE_PR] = [slow, slow, slow]
    w.script[api.CI_STATUS] = [CiStatus(CiState.NO_RUN)] * 2
    async with Run(ts2_env, w) as r:
        await r.start()
        # Steps longer than the retry delay: TS2 ends a retry's backoff at
        # the fast-forward's target.
        state = await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=5))
        state = await r.check(Phase.AWAIT_REVIEW)
        pushed_to_pr = state.wait_ci_started_at - w.pushes[0].commit_ts
        assert pushed_to_pr >= timedelta(minutes=12)
        assert w.records == [] and w.drafts == 0


async def test_X05_pr_creation_delayed_by_auth(ts2_env):
    w = World(new_key())
    w.script[api.OPEN_OR_UPDATE_PR] = [auth_dies]
    w.script[api.CI_STATUS] = [CiStatus(CiState.PENDING)] * 3
    async with Run(ts2_env, w) as r:
        await r.start()
        assert (await r.check(Phase.AUTH_PARKED_GITHUB)).auth_return_phase == Phase.PUSH
        await r.ff(timedelta(hours=5))
        w.github_ok = True
        await r.ff(timedelta(hours=2))
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert w.records == [] and w.drafts == 0 and w.prs_opened == [100]


async def test_P22_final_push_lost_completion_then_flap(ts2_env):
    w = World(new_key())

    def landed_then_flap(world, req):
        world.push(req)
        world.verdict = Verdict.PENDING
        raise Fail(errors.CONDITION_NOT_MET).error()

    w.script[api.PUSH_BRANCH] = [LINT, LINT, LINT, landed_then_flap]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_FLAPPED
        assert w.record is not None and w.record.note == RecordNote.FINAL_PUSHED
        assert w.record.attempts_counted == 3
        w.verdict = Verdict.MET
        await restart(r)
        await r.check(Phase.NEEDS_HUMAN)
        assert w.prs_opened == [] and len(w.claude_jobs) == 3


async def test_G08_restart_before_the_draft_retry(ts2_env):
    w = World(new_key(), ci=ci(CiState.ABNORMAL))
    w.broken[api.CONVERT_TO_DRAFT] = Fail(errors.GITHUB_TRANSIENT)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        await r.ff(H)
        assert w.record is not None and w.record.note == RecordNote.DRAFT_FAILED
        await restart(r)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.draft_pending
        del w.broken[api.CONVERT_TO_DRAFT]
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert not state.watch_only and not state.draft_pending
        assert w.pr is not None and w.pr.draft


async def test_F01_record_retry_keeps_the_parks_record(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [
        ClaudeOutcome(ClaudeStatus.CANNOT_REMOVE, "0" * 40, "", "", "no", "", 1)
    ]
    w.broken[api.WRITE_RECORD] = Fail(errors.GITHUB_TRANSIENT)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        await r.ff(H)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.pending_record is not None and not state.record_written
        del w.broken[api.WRITE_RECORD]
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.record_written and state.pending_record is None
        # As built at the park, from EDIT: attempt 1 was not completed.
        assert w.record is not None and w.record.attempts_counted == 0
        assert w.record.park_reason == ParkReason.CANNOT_REMOVE


async def test_Z04_adopt_open_pr_without_branch_or_marker(ts2_env):
    w = World(new_key(), ci=ci(CiState.RED))
    w.pr = PrInfo(100, PrStatus.OPEN, False, sha(9))
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.PATCH_DOES_NOT_APPLY
        assert w.claude_jobs == []


@pytest.mark.parametrize(
    ("attempt", "base"), [(7, sha(1)), (1, "d" * 40)], ids=["attempt", "base"]
)
async def test_N04_corrupted_state_in_edit(ts2_env, attempt, base):
    w = World(new_key())
    corrupt = WfuState(w.key, phase=Phase.EDIT, attempt=attempt, base_sha=base)
    async with Run(ts2_env, w) as r:
        await r.start(corrupt)
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert (state.attempt, state.base_sha) == (1, sha(1))
        assert [j.attempt for j in w.claude_jobs] == [attempt, 1]
        assert state.sessions_used == 1 and w.prs_opened == [100]


async def test_U08_notice_dropped_after_merge(ts2_env):
    w = World(new_key(), ci=ci(CiState.ABNORMAL))
    w.script[api.COMMENT] = [auth_dies]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.until(Phase.AUTH_PARKED_GITHUB, step=M)
        assert state.pending_notice is not None
        w.merge()
        w.github_ok = True
        await r.check(Phase.DONE, done=True)
        assert w.comments == {}


async def test_K10_closing_record_after_a_park(ts2_env):
    w = World(new_key(), ci=ci(CiState.ABNORMAL))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        assert w.record is not None and w.record.phase == Phase.NEEDS_HUMAN
        w.merge()
        await r.check(Phase.DONE, done=True)
        assert w.record.phase == Phase.DONE


async def test_K01_readded_key_after_gone_starts_clean(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN)
    present = w.sites
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.NEEDS_HUMAN)
        w.remove_tag()
        await r.ff(timedelta(hours=7))
        w.advance_master()
        await r.check(Phase.GONE, done=True)
        assert w.record is not None and w.record.phase == Phase.GONE
        w.sites = present
        w.advance_master()
        w.verdict = Verdict.MET
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.claude_jobs) == 1


async def test_K09_restart_keeps_a_paused_schedule(ts2_env):
    client = ts2_env.client
    await ensure_schedule(client)
    handle = client.get_schedule_handle(api.RECONCILE_SCHEDULE_ID)
    try:
        await handle.pause(note="owner: hold reconcile")
        await ensure_schedule(client)
        state = (await handle.describe()).schedule.state
        assert state.paused and state.note == "owner: hold reconcile"
    finally:
        await handle.delete()


async def test_K08_tracking_issue_back_within_one_poll(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN)
    w.broken[api.WRITE_RECORD] = Fail(
        errors.TRACKING_ISSUE_UNAVAILABLE, non_retryable=True
    )
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.TRACKING_ISSUE_UNAVAILABLE
        assert state.pending_record is not None
        assert state.pending_record.park_reason == ParkReason.CONDITION_NEEDS_HUMAN
        del w.broken[api.WRITE_RECORD]
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_NEEDS_HUMAN
        assert state.record_written and w.record is not None
        assert w.record.park_reason == ParkReason.CONDITION_NEEDS_HUMAN


@pytest.mark.parametrize(("behind", "fresh"), [(20, False), (21, True)])
async def test_P23_fresh_base_boundary(ts2_env, behind, fresh):
    w = World(new_key(), ci=red_first(behind_by=behind))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=M)
        w.advance_master(behind)
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=30))
        await r.check(Phase.AWAIT_REVIEW)
        second = w.claude_jobs[1]
        assert second.fresh_base == fresh
        assert second.base_sha == (sha(1 + behind) if fresh else sha(1))


async def test_P01_attempt_notes_reach_the_marker(ts2_env):
    w = World(new_key())
    long_risks = "r" * 2000

    def with_notes(world, req):
        return replace(
            removed(world, req), summary="dropped the tag", risk_notes=long_risks
        )

    w.script[api.CLAUDE_EDIT] = [with_notes]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.check(Phase.AWAIT_REVIEW)
        assert w.pushes[0].notes == attempt_notes("dropped the tag", long_risks)
        assert w.log is not None
        [entry] = w.log.entries
        assert entry.notes.startswith("dropped the tag\n\nRisks: rrr")
        assert len(entry.notes) == NOTES_MAX


async def test_P11_final_push_carries_its_patchs_notes(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [
        lambda world, req, n=n: replace(removed(world, req), summary=f"try {n}")
        for n in (1, 2, 3)
    ]
    w.script[api.PUSH_BRANCH] = [LINT, LINT, LINT, lambda world, req: world.push(req)]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.NEEDS_HUMAN)
        final = w.pushes[3]
        assert final.final and final.notes == "try 3"
        assert w.log is not None and [e.notes for e in w.log.entries] == ["try 3"]


async def test_N04_invalid_request_counts_its_sessions(ts2_env):
    w = World(new_key())
    # Earlier runs of this job started two sessions before the relay found
    # the request invalid.
    w.script[api.CLAUDE_EDIT] = [
        Fail(errors.INVALID_REQUEST, SessionDetails(2), non_retryable=True)
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        # Re-derived at PREPARE, the two sessions kept, plus the next job's.
        assert state.sessions_used == 3
        assert [j.attempt for j in w.claude_jobs] == [1, 1]
