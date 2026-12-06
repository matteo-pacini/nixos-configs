"""Per-phase crash scenarios shared by the restart rows: R01-R09 (worker
restart on TS2), R10-R18 (server and worker restart on DEV-R) and R19 (worker
restart on TS1).

Each scenario brings a fresh World's workflow into its phase, calls
``crash``, then lets the user merge; the end state must be DONE with one
Claude job, one pushed commit and one PR.
"""

import asyncio
from collections.abc import Awaitable, Callable
from datetime import timedelta

from wfu import api, timing
from wfu.models import CiState, Phase, Verdict
from wfu_harness import Run
from wfu_world import World, ci, new_key

Crash = Callable[[Run], Awaitable[None]]

PHASES = [
    "waiting",
    "prepare",
    "edit",
    "push",
    "wait_ci",
    "await_review",
    "needs_human",
    "auth_parked",
    "after_can",
]
"""In row order: R01..R09, R10..R18 and R19's variants."""


def short_activity_timeouts(monkeypatch) -> None:
    """A crashed worker's activity attempt times out in seconds, not
    minutes (the clock does not skip while one is in flight)."""
    monkeypatch.setattr(timing, "FIND_RECORD_TIMEOUT", timedelta(seconds=3))
    monkeypatch.setattr(timing, "CLAUDE_EDIT_HEARTBEAT", timedelta(seconds=2))
    monkeypatch.setattr(timing, "PUSH_HEARTBEAT", timedelta(seconds=2))


async def entered(w: World, name: str) -> None:
    for _ in range(400):
        if w.entered[name]:
            return
        await asyncio.sleep(0.05)
    raise AssertionError(f"{name} never started")


async def run_scenario(
    phase: str, env, crash: Crash, step: timedelta, monkeypatch, **run_kwargs
) -> None:
    held = {
        "prepare": api.FIND_RECORD_FOR_KEY,
        "edit": api.CLAUDE_EDIT,
        "push": api.PUSH_BRANCH,
    }
    w = World(new_key())
    if phase in ("waiting", "after_can"):
        w.verdict = Verdict.PENDING
    if phase == "after_can":
        monkeypatch.setattr(timing, "CAN_TEST_ITERATIONS", 1)
    if phase == "wait_ci":
        w.ci = ci(CiState.PENDING)
    if phase == "needs_human":
        w.ci = ci(CiState.ABNORMAL)
    if phase == "auth_parked":
        w.github_ok = False
    if phase in held:
        w.hold[held[phase]] = asyncio.Event()
    async with Run(env, w, **run_kwargs) as r:
        await r.start(settle=phase not in held)
        if phase in held:
            await entered(w, held[phase])
        elif phase == "after_can":
            await r.ff(timing.POLL_INTERVAL + timing.POLL_JITTER)
            assert len(await r.histories()) >= 2
        else:
            target = {
                "waiting": Phase.WAITING,
                "wait_ci": Phase.WAIT_CI,
                "await_review": Phase.AWAIT_REVIEW,
                "needs_human": Phase.NEEDS_HUMAN,
                "auth_parked": Phase.AUTH_PARKED_GITHUB,
            }[phase]
            await r.until(target, step=step)
        await crash(r)
        for event in w.hold.values():
            event.set()
        w.verdict = Verdict.MET
        w.github_ok = True
        if phase == "wait_ci":
            w.ci = ci(CiState.GREEN)
        if phase in ("waiting", "after_can", "auth_parked"):
            # Up to the next poll (or probe), which is far longer than step.
            await r.ff(timing.POLL_INTERVAL + timing.POLL_JITTER)
        if phase != "needs_human":
            await r.until(Phase.AWAIT_REVIEW, step=step, limit=200)
        w.merge() if w.pr is not None else None
        assert w.pr is not None
        await r.check(Phase.DONE, done=True)
        assert len({j.job_id for j in w.claude_jobs}) == 1
        assert len(w.ref_updates) == 1 and w.prs_opened == [100]
        parks = 1 if phase == "needs_human" else 0
        assert w.calls[api.COMMENT] == parks
        # A park's record, then its rewrite when the merge ends the key.
        assert [r.phase for r in w.records] == [Phase.NEEDS_HUMAN, Phase.DONE] * parks
