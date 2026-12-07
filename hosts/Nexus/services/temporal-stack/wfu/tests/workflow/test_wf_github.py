"""GitHub rows of design §8.2 on TS2: rate limits, auth, draft failure."""

from datetime import timedelta

import pytest
from temporalio.api.enums.v1 import EventType

from wfu import api, errors
from wfu.models import (
    CiState,
    ClaudeOutcome,
    ClaudeStatus,
    ParkReason,
    Phase,
    RecordNote,
    Verdict,
)
from wfu_harness import Run
from wfu_world import Fail, World, ci, new_key, red_first, removed

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

H = timedelta(hours=1)


def auth() -> Fail:
    return Fail(errors.GITHUB_AUTH_FAILED)


async def test_G01_primary_rate_limit_push(ts2_env):
    w = World(new_key())
    w.script[api.PUSH_BRANCH] = [
        Fail(errors.GITHUB_TRANSIENT, next_retry_delay=timedelta(minutes=40))
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        await r.check(Phase.AWAIT_REVIEW)
        [push_run] = [
            h
            for h in await r.histories()
            if any(
                e.activity_task_scheduled_event_attributes.activity_type.name
                == api.PUSH_BRANCH
                for e in h.events
            )
        ]
        push = next(
            e
            for e in push_run.events
            if e.event_type == EventType.EVENT_TYPE_ACTIVITY_TASK_SCHEDULED
            and e.activity_task_scheduled_event_attributes.activity_type.name
            == api.PUSH_BRANCH
        )
        done = next(
            e
            for e in push_run.events
            if e.event_type == EventType.EVENT_TYPE_ACTIVITY_TASK_COMPLETED
            and e.activity_task_completed_event_attributes.scheduled_event_id
            == push.event_id
        )
        wait = done.event_time.ToDatetime() - push.event_time.ToDatetime()
        assert wait >= timedelta(minutes=40)
        assert w.calls[api.PUSH_BRANCH] == 2
        assert len(w.ref_updates) == 1 and w.prs_opened == [100]


async def test_G04_auth_fail_at_mint(ts2_env):
    w = World(new_key(), verdict=Verdict.PENDING, github_ok=False)
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.WAITING
        await r.ff(timedelta(hours=13))
        assert (await r.state()).phase == Phase.AUTH_PARKED_GITHUB
        assert w.calls[api.PROBE_GITHUB] == 2
        assert w.comments == {} and w.records == []
        w.github_ok = True
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.WAITING)
        assert state.auth_return_phase is None
        timers = (await r.facts()).timers
        assert timers[:3] == [timedelta(hours=6)] * 3


async def test_G05_key_unreadable_in_check(ts2_env):
    w = World(new_key(), verdict=Verdict.PENDING)
    w.script[api.CHECK_CONDITION] = [auth()]
    async with Run(ts2_env, w) as r:
        await r.start()
        assert (
            await r.check(Phase.AUTH_PARKED_GITHUB)
        ).auth_return_phase == Phase.WAITING
        await r.ff(timedelta(hours=7))
        await r.check(Phase.WAITING)
        assert w.calls[api.PROBE_GITHUB] == 1


async def test_G07_auth_fail_in_wait_ci(ts2_env):
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await r.start()
        started = (
            await r.until(Phase.WAIT_CI, step=timedelta(minutes=1))
        ).wait_ci_started_at
        w.github_ok = False
        await r.ff(timedelta(minutes=10))
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.WAIT_CI
        assert state.wait_ci_started_at == started
        await r.ff(timedelta(hours=6))
        w.github_ok = True
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CI_CEILING
        assert state.wait_ci_started_at == started
        assert w.prs_opened == [100] and len(w.ref_updates) == 1


async def test_G08_draft_conversion_fails(ts2_env):
    w = World(new_key(), ci=ci(CiState.ABNORMAL))
    w.broken[api.CONVERT_TO_DRAFT] = Fail(errors.GITHUB_TRANSIENT)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.ff(timedelta(hours=1))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CI_ABNORMAL
        assert w.calls[api.CONVERT_TO_DRAFT] == 5
        assert w.record is not None and w.record.note == RecordNote.DRAFT_FAILED
        assert len(w.comments) == 1 and state.draft_pending
        # The ready PR is not the owner's flip: the poll retries the draft.
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.draft_pending and not state.watch_only
        assert w.calls[api.CONVERT_TO_DRAFT] == 10
        del w.broken[api.CONVERT_TO_DRAFT]
        await r.ff(timedelta(hours=6))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert not state.draft_pending and w.pr is not None and w.pr.draft


async def test_G10_auth_fail_inside_push(ts2_env):
    w = World(new_key())

    def land_then_fail(world, req):
        world.push(req)
        world.github_ok = False
        raise auth().error()

    w.script[api.PUSH_BRANCH] = [land_then_fail]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.PUSH and state.pending_push is not None
        expected = w.commit_for(state.pending_push)
        await r.ff(timedelta(hours=7))
        w.github_ok = True
        await r.until(Phase.AWAIT_REVIEW)
        assert w.ref_updates == [expected]
        assert w.pr is not None and w.pr.head_sha == expected
        assert w.calls[api.PUSH_BRANCH] == 2 and w.prs_opened == [100]


async def test_G11_auth_fail_in_waiting(ts2_env):
    w = World(new_key(), verdict=Verdict.PENDING)
    async with Run(ts2_env, w) as r:
        await r.start()
        w.github_ok = False
        await r.ff(timedelta(hours=13))
        assert (
            await r.check(Phase.AUTH_PARKED_GITHUB)
        ).auth_return_phase == Phase.WAITING
        w.github_ok = True
        await r.ff(timedelta(hours=7))
        await r.check(Phase.WAITING)


async def test_G11_auth_fail_in_prepare(ts2_env):
    w = World(new_key())
    w.script[api.FIND_RECORD_FOR_KEY] = [auth()]
    async with Run(ts2_env, w) as r:
        await r.start()
        assert (
            await r.check(Phase.AUTH_PARKED_GITHUB)
        ).auth_return_phase == Phase.PREPARE
        await r.ff(timedelta(hours=7))
        await r.until(Phase.AWAIT_REVIEW)
        await r.check(Phase.AWAIT_REVIEW)
        assert w.calls[api.FIND_RECORD_FOR_KEY] == 2 and len(w.claude_jobs) == 1


async def test_G11_auth_fail_in_await_review(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        w.github_ok = False
        await r.ff(H)
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.AWAIT_REVIEW
        w.github_ok = True
        await r.ff(timedelta(hours=7))
        await r.check(Phase.AWAIT_REVIEW)


async def test_G11_auth_fail_in_parked(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.NEEDS_HUMAN)
        w.github_ok = False
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.NEEDS_HUMAN
        assert state.park_reason == ParkReason.CONDITION_NEEDS_HUMAN
        w.github_ok = True
        await r.ff(timedelta(hours=7))
        await r.check(Phase.NEEDS_HUMAN)


async def test_G10_auth_fail_in_push_pr_state(ts2_env):
    w = World(new_key(), ci=red_first())

    def edit_then_auth_breaks(world, req):
        outcome = removed(world, req)
        world.github_ok = False
        return outcome

    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        edit_then_auth_breaks,
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.until(Phase.AUTH_PARKED_GITHUB, step=timedelta(minutes=10))
        assert state.auth_return_phase == Phase.PUSH
        held = state.pending_push
        assert held is not None
        w.github_ok = True
        await r.ff(timedelta(hours=7))
        await r.until(Phase.AWAIT_REVIEW, step=H)
        await r.check(Phase.AWAIT_REVIEW)
        assert [j.attempt for j in w.claude_jobs] == [1, 2]
        assert w.pushes[-1] == held
        assert w.ref_updates[-1] == w.commit_for(held) and len(w.ref_updates) == 2


async def test_G05_auth_fail_in_claude_edit(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [auth()]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.EDIT and state.attempt == 1
        await r.ff(timedelta(hours=7))
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=1))
        await r.check(Phase.AWAIT_REVIEW)
        assert [j.attempt for j in w.claude_jobs] == [1, 1]


def auth_dies(world, *args):
    world.github_ok = False
    raise auth().error()


async def park_completes_after_auth(r: Run, w: World, reason: ParkReason) -> None:
    """The park is committed despite the auth failure; after recovery the
    parked poll completes the draft, the comment and the record."""
    state = await r.check(Phase.AUTH_PARKED_GITHUB)
    assert state.auth_return_phase == Phase.NEEDS_HUMAN
    assert state.park_reason == reason and w.records == []
    w.github_ok = True
    await r.ff(timedelta(hours=7))
    state = await r.check(Phase.NEEDS_HUMAN)
    await r.ff(timedelta(hours=6))
    state = await r.check(Phase.NEEDS_HUMAN)
    assert state.park_reason == reason and not state.draft_pending
    assert state.pending_notice is None and state.record_written
    assert w.pr is not None and w.pr.draft
    assert [c.park_reason for c in w.comments.values()] == [reason]
    assert len(w.records) == 1


@pytest.mark.parametrize("name", [api.CONVERT_TO_DRAFT, api.COMMENT])
async def test_G08_auth_fail_during_park(ts2_env, name):
    w = World(new_key(), ci=ci(CiState.ABNORMAL))
    w.script[name] = [auth_dies]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AUTH_PARKED_GITHUB, step=timedelta(minutes=1))
        await park_completes_after_auth(r, w, ParkReason.CI_ABNORMAL)


async def test_G08_auth_fail_during_park_from_edit(ts2_env):
    w = World(new_key(), ci=red_first())
    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        ClaudeOutcome(ClaudeStatus.CANNOT_REMOVE, "0" * 40, "", "", "no", "", 1),
    ]
    w.script[api.CONVERT_TO_DRAFT] = [auth_dies]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AUTH_PARKED_GITHUB, step=timedelta(minutes=10))
        await park_completes_after_auth(r, w, ParkReason.CANNOT_REMOVE)
        assert len(w.claude_jobs) == 2


@pytest.mark.slow
async def test_G08_auth_fail_during_recheck_park(ts2_env):
    w = World(new_key())
    w.script[api.CONVERT_TO_DRAFT] = [auth_dies]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=1))
        w.verdict = Verdict.PENDING
        await r.until(Phase.AUTH_PARKED_GITHUB, step=timedelta(hours=1))
        await park_completes_after_auth(r, w, ParkReason.CONDITION_FLAPPED)
