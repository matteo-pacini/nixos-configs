"""Server and worker restart per phase (R10-R18) on DEV-R: the dev server is
killed and restarted on the same database file, with real time and a
seconds-long timing profile."""

import os
from collections.abc import AsyncIterator
from datetime import timedelta

import pytest
import pytest_asyncio
from temporalio.testing import WorkflowEnvironment

from wfu import api, timing
from wfu_crash import PHASES, run_scenario, short_activity_timeouts
from wfu_harness import Run, _binary

pytestmark = [pytest.mark.devr, pytest.mark.asyncio(loop_scope="module")]

S = timedelta(seconds=1)

PROFILE = {
    "POLL_INTERVAL": 2 * S,
    "POLL_JITTER": timedelta(0),
    "CI_POLL_FIRST": S,
    "CI_POLL_FAST": S,
    "CI_POLL_FAST_UNTIL": 3 * S,
    "CI_POLL_SLOW": S,
    "CI_NO_RUN_AFTER": 60 * S,
    "CI_CEILING": 600 * S,
    "AWAIT_REVIEW_POLL": S,
    "PARKED_POLL": S,
    "GITHUB_AUTH_PROBE": S,
    "CLAUDE_AUTH_RETRY": S,
    "READ_FAILURE_BACKOFF_FIRST": S,
    "SCAN_MASTER_RETRY_FIRST": S / 2,
    "CHECK_CONDITION_RETRY_FIRST": S / 2,
    "FIND_RECORD_RETRY_FIRST": S / 2,
    "CLAUDE_EDIT_RETRY_FIRST": S / 2,
    "PUSH_RETRY_FIRST": S / 2,
    "CI_STATUS_RETRY_FIRST": S / 2,
    "PR_STATE_RETRY_FIRST": S / 2,
}


async def start_server(db: str) -> WorkflowEnvironment:
    return await WorkflowEnvironment.start_local(
        dev_server_existing_path=_binary("WFU_TEMPORAL_CLI"),
        dev_server_database_filename=db,
        dev_server_startup_timeout=timedelta(seconds=60),
        search_attributes=[api.SA_STATE, api.SA_KEY],
    )


class Server:
    """A dev server on one database file that ``restart`` kills and starts
    again."""

    def __init__(self, db: str) -> None:
        self.db = db
        self.env: WorkflowEnvironment | None = None

    async def restart(self, r: Run) -> None:
        await r.stop_workers()
        assert self.env is not None
        await self.env.shutdown()
        self.env = await start_server(self.db)
        r.env = self.env
        r.client = self.env.client
        await r.start_workers()


@pytest_asyncio.fixture(loop_scope="module")
async def server(tmp_path) -> AsyncIterator[Server]:
    srv = Server(os.path.join(tmp_path, "temporal.db"))
    srv.env = await start_server(srv.db)
    try:
        yield srv
    finally:
        await srv.env.shutdown()


async def reboot_in(server: Server, phase: str, monkeypatch) -> None:
    for name, value in PROFILE.items():
        monkeypatch.setattr(timing, name, value)
    short_activity_timeouts(monkeypatch)
    assert server.env is not None
    await run_scenario(phase, server.env, server.restart, S, monkeypatch)


async def test_R10_server_restart_waiting(server, monkeypatch):
    await reboot_in(server, PHASES[0], monkeypatch)


async def test_R11_server_restart_prepare(server, monkeypatch):
    await reboot_in(server, PHASES[1], monkeypatch)


async def test_R12_server_restart_edit(server, monkeypatch):
    await reboot_in(server, PHASES[2], monkeypatch)


async def test_R13_server_restart_push(server, monkeypatch):
    await reboot_in(server, PHASES[3], monkeypatch)


async def test_R14_server_restart_wait_ci(server, monkeypatch):
    await reboot_in(server, PHASES[4], monkeypatch)


async def test_R15_server_restart_await_review(server, monkeypatch):
    await reboot_in(server, PHASES[5], monkeypatch)


async def test_R16_server_restart_needs_human(server, monkeypatch):
    await reboot_in(server, PHASES[6], monkeypatch)


async def test_R17_server_restart_auth_parked(server, monkeypatch):
    await reboot_in(server, PHASES[7], monkeypatch)


async def test_R18_server_restart_after_can(server, monkeypatch):
    await reboot_in(server, PHASES[8], monkeypatch)
