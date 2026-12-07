"""The hold switch (H rows, beyond design §8.2): with WFU_HOLD_BEFORE_EDIT on,
a key that would edit, push or open a PR is HELD instead."""

from datetime import timedelta

import pytest

from wfu import api, timing
from wfu.models import (
    CiState,
    CiStatus,
    ParkReason,
    Phase,
    RecordComment,
    Verdict,
)
from wfu_harness import Run
from wfu_world import World, new_key, removed

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)
H = timedelta(hours=1)
POLL = timedelta(hours=13)
"""Longer than POLL_INTERVAL plus its jitter: one WAITING check while held."""

EFFECTS = (
    api.CLAUDE_EDIT,
    api.PUSH_BRANCH,
    api.OPEN_OR_UPDATE_PR,
    api.CONVERT_TO_DRAFT,
)


def held_records(w: World) -> list[RecordComment]:
    return [r for r in w.records if r.phase == Phase.HELD]


async def test_H01_met_and_held(ts2_env):
    w = World(new_key(), hold_switch=True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.HELD, step=M)
        await r.ff(timedelta(hours=5))
        state = await r.check(Phase.HELD)
        assert state.park_reason == ParkReason.HELD_BEFORE_EDIT
        [record] = held_records(w)
        assert record.park_reason == ParkReason.HELD_BEFORE_EDIT
        assert record.attempts_counted == 0 and w.record == record
        assert all(w.calls[name] == 0 for name in EFFECTS)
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
        state = await r.check(Phase.HELD)
        assert len(w.claude_jobs) == 1 and len(w.ref_updates) == 1
        assert w.calls[api.CONVERT_TO_DRAFT] == 0
        # EDIT(2) had not run: attempt 1 completed.
        [record] = held_records(w)
        assert state.attempt == record.attempts_counted == 1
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
        assert len(w.claude_jobs) == 1
        assert not w.pushes and w.calls[api.OPEN_OR_UPDATE_PR] == 0
        [record] = held_records(w)
        assert state.attempt == record.attempts_counted == 0
        assert record.sessions_used == 1
        w.hold_switch = False
        await r.until(Phase.AWAIT_REVIEW, step=M, limit=120)
        state = await r.check(Phase.AWAIT_REVIEW)
        # The dropped push's attempt runs again; its session stays counted.
        assert [j.attempt for j in w.claude_jobs] == [1, 1]
        assert state.attempt == 1 and state.sessions_used == 2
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
        assert all(w.calls[name] == 0 for name in EFFECTS)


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
        assert all(w.calls[name] == 0 for name in EFFECTS)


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
