"""Continue-as-new rows of design §8.2 on TS2."""

import json
from dataclasses import replace
from datetime import timedelta

import pytest

from wfu import api, errors, protocol, timing
from wfu.errors import LintDetails
from wfu.models import (
    CiFacts,
    CiState,
    CiStatus,
    LastPushable,
    Phase,
    Verdict,
    WfuState,
)
from wfu_harness import Run
from wfu_world import Fail, World, ci, new_key, removed, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)
H = timedelta(hours=1)


@pytest.fixture
def can_every(monkeypatch):
    def every(iterations: int) -> None:
        monkeypatch.setattr(timing, "CAN_TEST_ITERATIONS", iterations)

    return every


def carried(inputs: list[WfuState | None], phase: Phase) -> list[WfuState]:
    return [s for s in inputs if s is not None and s.phase == phase]


async def test_N01_long_waiting(ts2_env, can_every):
    can_every(2)
    w = World(new_key(), verdict=Verdict.PENDING)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.ff(timedelta(days=3))
        state = await r.check(Phase.WAITING)
        inputs = await r.inputs()
        assert len(inputs) >= 3 and inputs[0] is None
        assert all(s == replace(state, phase=Phase.WAITING) for s in inputs[1:])
        desc = await r.handle().describe()
        assert desc.typed_search_attributes.get(api.SA_KEY) == w.key.key
        assert 5 <= w.calls[api.CHECK_CONDITION] <= 7


async def test_N02_can_at_every_boundary(ts2_env, can_every, monkeypatch):
    can_every(1)
    monkeypatch.setattr(timing, "CI_CEILING", timedelta(hours=12))
    w = World(new_key())
    w.script[api.CI_STATUS] = [CiStatus(CiState.PENDING)] * 4
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=M)
        await r.ff(timedelta(minutes=3))
        w.github_ok = False
        await r.ff(timedelta(minutes=2))
        assert (await r.state()).phase == Phase.AUTH_PARKED_GITHUB
        await r.ff(timedelta(hours=5))
        w.github_ok = True
        await r.until(Phase.AWAIT_REVIEW, step=H)
        for _ in range(4):
            await r.ff(timedelta(minutes=30))
        await r.check(Phase.AWAIT_REVIEW)
        inputs = await r.inputs()
        wait_ci = carried(inputs, Phase.WAIT_CI)
        assert len(wait_ci) >= 3
        assert len({s.wait_ci_started_at for s in wait_ci}) == 1
        steps = [s.ci_poll_step for s in wait_ci]
        assert steps == sorted(steps) and steps[-1] > steps[0]
        parked = carried(inputs, Phase.AUTH_PARKED_GITHUB)
        assert parked and {s.auth_return_phase for s in parked} == {Phase.WAIT_CI}
        review = carried(inputs, Phase.AWAIT_REVIEW)
        assert len(review) >= 3
        assert len({s.await_review_started_at for s in review}) == 1
        assert {(s.pr, s.attempt, s.base_sha) for s in review} == {(100, 1, sha(1))}
        assert w.prs_opened == [100] and len(w.ref_updates) == 1


async def test_N03_can_in_auth_parked_and_parked(ts2_env, can_every):
    can_every(1)
    w = World(new_key(), verdict=Verdict.PENDING, github_ok=False)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.ff(timedelta(hours=20))
        w.github_ok = True
        w.verdict = Verdict.NEEDS_HUMAN
        for _ in range(5):
            await r.ff(timedelta(hours=6))
        state = await r.check(Phase.NEEDS_HUMAN)
        inputs = await r.inputs()
        parked = carried(inputs, Phase.AUTH_PARKED_GITHUB)
        assert len(parked) >= 3
        assert {s.auth_return_phase for s in parked} == {Phase.WAITING}
        needs_human = carried(inputs, Phase.NEEDS_HUMAN)
        assert len(needs_human) >= 2
        assert {s.park_reason for s in needs_human} == {state.park_reason}
        assert len(w.records) == 1


async def test_N04_corrupted_carried_state(ts2_env):
    w = World(new_key())
    corrupt = WfuState(
        w.key,
        phase=Phase.WAITING,
        attempt=7,
        pr=999,
        base_sha="not-a-sha",
        last_pushed_sha="bad",
        ci_run=5,
        last_pushable=LastPushable("job", "bad", "-x\n", "msg"),
        fresh_base=True,
        watch_only=True,
        ci_poll_step=40,
    )
    async with Run(ts2_env, w) as r:
        await r.start(corrupt)
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert (state.attempt, state.pr, state.base_sha) == (1, 100, sha(1))
        assert not state.watch_only and state.last_pushable is None
        [job] = w.claude_jobs
        assert (job.attempt, job.base_sha, job.fresh_base, job.ci_run) == (
            1,
            sha(1),
            False,
            None,
        )
        assert w.prs_opened == [100] and len(w.ref_updates) == 1
        w.merge()
        await r.check(Phase.DONE, done=True)


async def test_N05_await_review_interval_switch(ts2_env, can_every, monkeypatch):
    can_every(2)
    monkeypatch.setattr(timing, "AWAIT_REVIEW_POLL", timedelta(hours=12))
    monkeypatch.setattr(timing, "AWAIT_REVIEW_FAST_FOR", timedelta(days=2))
    monkeypatch.setattr(timing, "AWAIT_REVIEW_SLOW_POLL", timedelta(days=1))
    w = World(new_key(), ci=ci(CiState.GREEN))
    async with Run(ts2_env, w) as r:
        await r.start()
        start = (await r.until(Phase.AWAIT_REVIEW, step=M)).await_review_started_at
        await r.ff(timedelta(days=5))
        await r.check(Phase.AWAIT_REVIEW)
        review = carried(await r.inputs(), Phase.AWAIT_REVIEW)
        assert len(review) >= 3 and {s.await_review_started_at for s in review} == {
            start
        }
        timers = [t for t in (await r.facts()).timers if t >= timedelta(hours=12)]
        assert timers[:4] == [timedelta(hours=12)] * 4
        assert timers[4:] and set(timers[4:]) == {timedelta(days=1)}


@pytest.mark.parametrize("phase", [Phase.WAIT_CI, Phase.AWAIT_REVIEW])
async def test_N04_corrupted_carried_state_with_pr(ts2_env, phase):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        clean = await r.until(Phase.AWAIT_REVIEW, step=M)
        await r.handle().terminate("test: corrupt and restart")
        corrupt = replace(
            clean,
            phase=phase,
            pr=999,
            attempt=7,
            base_sha="not-a-sha",
            last_pushed_sha="bad",
            ci_poll_step=40,
            watch_only=True,
        )
        await r.start(corrupt)
        # Up to the corrupted ladder step's poll (~90m after the push).
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=15))
        state = await r.check(Phase.AWAIT_REVIEW)
        assert (state.pr, state.attempt, state.base_sha) == (100, 1, sha(1))
        assert state.last_pushed_sha == w.ref_updates[0] and not state.watch_only
        assert len(w.claude_jobs) == 1 and w.prs_opened == [100]


def largest_diff(mark: str) -> str:
    """A two-line, non-ASCII diff whose JSON encoding is just within
    ``protocol.MAX_DIFF`` (each "é" encodes as six bytes)."""
    body = f"-{mark}\n+"
    room = protocol.MAX_DIFF - len(json.dumps(body + "\n"))
    return body + "é" * (room // len(json.dumps("é")[1:-1])) + "\n"


async def test_N02_can_with_largest_carried_diffs(ts2_env):
    w = World(new_key())
    big1, big2 = largest_diff("one"), largest_diff("two")
    assert len(json.dumps(big1)) <= protocol.MAX_DIFF
    assert len(json.dumps(big1)) > protocol.MAX_DIFF - 8
    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: replace(removed(world, req), diff=big1),
        lambda world, req: replace(removed(world, req), diff=big2),
    ]
    w.script[api.PUSH_BRANCH] = [
        Fail(errors.LOCAL_LINT_FAILED, LintDetails(CiFacts())),
        lambda world, req: world.push(req),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        # EDIT(2) → PUSH continued as new carrying pending_push (big2) and
        # last_pushable (big1).
        await r.until(Phase.AWAIT_REVIEW, step=M)
        pushes = [s for s in await r.inputs() if s and s.phase == Phase.PUSH]
        [attempt_2] = [s for s in pushes if s.attempt == 2]
        assert attempt_2.pending_push is not None
        assert attempt_2.pending_push.diff == big2
        assert attempt_2.last_pushable is not None
        assert attempt_2.last_pushable.diff == big1
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.ref_updates) == 1
