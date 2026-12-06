"""Versioning rows (V01-V04): the committed histories replay, an unpatched
reordering does not, ``patched()`` keeps both, and the fixtures are
append-only."""

import hashlib
from pathlib import Path

import pytest
from temporalio.api.enums.v1 import EventType
from temporalio.client import WorkflowHistory
from temporalio.worker import Replayer
from temporalio.workflow import NondeterminismError

from wfu import api
from wfu.models import Phase, Verdict
from wfu.worker import workflow_runner
from wfu.workflows import WaitForUpstream
from wfu_harness import Run
from wfu_variants import Patched, Reordered
from wfu_world import World, new_key

HISTORIES = Path(__file__).parent.parent / "histories"
MANIFEST = HISTORIES / "MANIFEST.sha256"


def fixtures() -> list[Path]:
    return sorted(HISTORIES.glob("*/*.json"))


def load(path: Path) -> WorkflowHistory:
    return WorkflowHistory.from_json(path.stem, path.read_text())


def first_waiting_run() -> WorkflowHistory:
    """C01's first run: WAITING, scan_master then check_condition."""
    [path] = [
        p
        for p in fixtures()
        if p.name.startswith("test_C01_merged_met_first_poll-")
        and p.name.endswith("-run0.json")
    ]
    return load(path)


async def replay(workflow: type, history: WorkflowHistory) -> Exception | None:
    replayer = Replayer(workflows=[workflow], workflow_runner=workflow_runner())
    result = await replayer.replay_workflow(history, raise_on_replay_failure=False)
    return result.replay_failure


@pytest.mark.replay
async def test_V01_replay_all_fixtures():
    paths = fixtures()
    assert len(paths) >= 50
    for path in paths:
        assert await replay(WaitForUpstream, load(path)) is None, path.name


@pytest.mark.replay
async def test_V02_unpatched_reorder_fails():
    failure = await replay(Reordered, first_waiting_run())
    assert isinstance(failure, NondeterminismError)


@pytest.mark.replay
async def test_V03_patched_replays_old_history():
    assert await replay(Patched, first_waiting_run()) is None


@pytest.mark.ts2
@pytest.mark.asyncio(loop_scope="module")
async def test_V03_patched_new_run_takes_new_branch(ts2_env):
    w = World(new_key(), verdict=Verdict.PENDING)
    async with Run(ts2_env, w, workflows=[Patched]) as r:
        await r.start()
        await r.check(Phase.WAITING, replay_with=Patched)
        [history] = await r.histories()
        kinds = [
            e.activity_task_scheduled_event_attributes.activity_type.name
            for e in history.events
            if e.event_type == EventType.EVENT_TYPE_ACTIVITY_TASK_SCHEDULED
        ]
        assert kinds[:2] == [api.CHECK_CONDITION, api.SCAN_MASTER]
        assert any(
            e.event_type == EventType.EVENT_TYPE_MARKER_RECORDED for e in history.events
        )
        assert isinstance(await replay(WaitForUpstream, history), NondeterminismError)


@pytest.mark.unit
def test_V04_fixtures_append_only():
    listed = {}
    for line in MANIFEST.read_text().splitlines():
        digest, name = line.split(maxsplit=1)
        listed[name] = digest
    present = {str(p.relative_to(HISTORIES)) for p in fixtures()}
    assert present == set(listed), "every fixture is listed, and only those"
    for name, digest in listed.items():
        data = (HISTORIES / name).read_bytes()
        assert hashlib.sha256(data).hexdigest() == digest, f"{name} changed"
