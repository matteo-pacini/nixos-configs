"""Worker crash per phase with the sticky cache on (R01-R09) on TS2."""

from datetime import timedelta

import pytest

from wfu_crash import PHASES, run_scenario, short_activity_timeouts
from wfu_harness import Run

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]


async def worker_crash(r: Run) -> None:
    await r.restart_workers()


async def crash_in(ts2_env, phase, monkeypatch):
    short_activity_timeouts(monkeypatch)
    await run_scenario(phase, ts2_env, worker_crash, timedelta(minutes=1), monkeypatch)


async def test_R01_worker_crash_waiting(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[0], monkeypatch)


async def test_R02_worker_crash_prepare(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[1], monkeypatch)


async def test_R03_worker_crash_edit(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[2], monkeypatch)


async def test_R04_worker_crash_push(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[3], monkeypatch)


async def test_R05_worker_crash_wait_ci(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[4], monkeypatch)


async def test_R06_worker_crash_await_review(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[5], monkeypatch)


async def test_R07_worker_crash_needs_human(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[6], monkeypatch)


async def test_R08_worker_crash_auth_parked(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[7], monkeypatch)


async def test_R09_worker_crash_after_can(ts2_env, monkeypatch):
    await crash_in(ts2_env, PHASES[8], monkeypatch)
