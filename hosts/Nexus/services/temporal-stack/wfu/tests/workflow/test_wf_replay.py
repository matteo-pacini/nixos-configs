"""Versioning rows (V01-V04): the committed histories replay, an unpatched
reordering does not, ``patched()`` keeps both, and the histories show every
phase boundary and edge in ``ITEMS``."""

from collections.abc import Callable, Sequence
from dataclasses import dataclass, field
from pathlib import Path

import pytest
from temporalio.api.common.v1 import Payload
from temporalio.api.enums.v1 import EventType, TimeoutType
from temporalio.api.failure.v1 import Failure
from temporalio.client import WorkflowHistory
from temporalio.converter import DataConverter
from temporalio.worker import Replayer
from temporalio.workflow import NondeterminismError

from wfu import api
from wfu.models import ParkReason, Phase, TagKey, Verdict, WfuState
from wfu.worker import workflow_runner
from wfu.workflows import WaitForUpstream
from wfu_harness import Run
from wfu_variants import Patched, Reordered
from wfu_world import World, new_key

HISTORIES = Path(__file__).parent.parent / "histories"
CONVERTER = DataConverter.default.payload_converter


def fixtures() -> list[Path]:
    return sorted(HISTORIES.glob("*/*.json"))


def load(path: Path) -> WorkflowHistory:
    return WorkflowHistory.from_json(path.stem, path.read_text())


@dataclass
class Shape:
    """What one recorded run did."""

    start: WfuState
    carried: WfuState | None = None
    """The state it continued as new with."""
    result: Phase | None = None
    cancelled: bool = False
    activities: list[str] = field(default_factory=list)
    crashed: list[str] = field(default_factory=list)
    """Activities started again after a worker crash: shut down, or silent
    past the heartbeat timeout."""
    timers: int = 0


def _inputs(payloads: Sequence[Payload]) -> tuple[TagKey, WfuState | None]:
    key, carried = CONVERTER.from_payloads(list(payloads), [TagKey, WfuState | None])
    return key, carried


def _worker_crash(failure: Failure) -> bool:
    return (
        failure.application_failure_info.type == "WorkerShutdown"
        or failure.timeout_failure_info.timeout_type
        == TimeoutType.TIMEOUT_TYPE_HEARTBEAT
    )


def shape(history: WorkflowHistory) -> Shape:
    first = history.events[0].workflow_execution_started_event_attributes
    key, carried = _inputs(first.input.payloads)
    out = Shape(carried or WfuState(key))
    names: dict[int, str] = {}
    for e in history.events:
        match e.event_type:
            case EventType.EVENT_TYPE_ACTIVITY_TASK_SCHEDULED:
                name = e.activity_task_scheduled_event_attributes.activity_type.name
                names[e.event_id] = name
                out.activities.append(name)
            case EventType.EVENT_TYPE_ACTIVITY_TASK_STARTED:
                started = e.activity_task_started_event_attributes
                if started.attempt > 1 and _worker_crash(started.last_failure):
                    out.crashed.append(names[started.scheduled_event_id])
            case EventType.EVENT_TYPE_TIMER_STARTED:
                out.timers += 1
            case EventType.EVENT_TYPE_WORKFLOW_EXECUTION_CONTINUED_AS_NEW:
                attrs = e.workflow_execution_continued_as_new_event_attributes
                out.carried = _inputs(attrs.input.payloads)[1]
            case EventType.EVENT_TYPE_WORKFLOW_EXECUTION_COMPLETED:
                attrs = e.workflow_execution_completed_event_attributes
                [payload] = attrs.result.payloads
                out.result = CONVERTER.from_payload(payload, Phase)
            case EventType.EVENT_TYPE_WORKFLOW_EXECUTION_CANCELED:
                out.cancelled = True
    return out


def went(start: Phase, *to: Phase) -> Callable[[Shape], bool]:
    """A run in ``start`` that continued as new in one of ``to``."""
    return lambda s: (
        s.start.phase == start and s.carried is not None and s.carried.phase in to
    )


ITEMS: dict[str, Callable[[Shape], bool]] = {
    "WAITING -> PREPARE (condition met)": went(Phase.WAITING, Phase.PREPARE),
    "HELD -> released": went(Phase.HELD, Phase.PREPARE, Phase.PUSH, Phase.FINAL),
    "PREPARE -> EDIT": went(Phase.PREPARE, Phase.EDIT),
    "EDIT -> PUSH": went(Phase.EDIT, Phase.PUSH),
    "PUSH -> WAIT_CI": went(Phase.PUSH, Phase.WAIT_CI),
    "WAIT_CI green -> AWAIT_REVIEW": went(Phase.WAIT_CI, Phase.AWAIT_REVIEW),
    "WAIT_CI red -> EDIT (next attempt)": lambda s: (
        went(Phase.WAIT_CI, Phase.EDIT)(s)
        and s.carried is not None
        and s.carried.attempt > s.start.attempt
    ),
    "AWAIT_REVIEW -> DONE": lambda s: (
        s.start.phase == Phase.AWAIT_REVIEW and s.result == Phase.DONE
    ),
    "AWAIT_REVIEW -> REJECTED": went(Phase.AWAIT_REVIEW, Phase.REJECTED),
    "continue-as-new within a phase, carrying its state": lambda s: (
        s.carried is not None
        and s.carried.phase == s.start.phase
        and s.carried.pending_reset_at is not None
    ),
    "worker crash mid-activity, resumed": lambda s: (
        api.CLAUDE_EDIT in s.crashed and went(Phase.EDIT, Phase.PUSH)(s)
    ),
    "usage limit: the delayed retry": lambda s: (
        s.start.pending_reset_at is not None
        and s.timers > 0
        and went(Phase.EDIT, Phase.PUSH)(s)
    ),
    "attempts exhausted -> NEEDS_HUMAN": lambda s: (
        s.carried is not None
        and s.carried.phase == Phase.NEEDS_HUMAN
        and s.carried.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
    ),
    "-> HUMAN_TOOK_OVER": lambda s: (
        s.carried is not None and s.carried.phase == Phase.HUMAN_TOOK_OVER
    ),
    "cancellation": lambda s: s.cancelled,
}
"""What the recorded histories must show between them, each item by at least
one run (tests/histories/README.md)."""


def first_waiting_run() -> WorkflowHistory:
    """A WAITING run: scan_master, then check_condition."""
    for path in fixtures():
        history = load(path)
        run = shape(history)
        if run.start.phase == Phase.WAITING and run.activities[:2] == [
            api.SCAN_MASTER,
            api.CHECK_CONDITION,
        ]:
            return history
    raise AssertionError("no recorded WAITING run")


async def replay(workflow: type, history: WorkflowHistory) -> Exception | None:
    replayer = Replayer(workflows=[workflow], workflow_runner=workflow_runner())
    result = await replayer.replay_workflow(history, raise_on_replay_failure=False)
    return result.replay_failure


@pytest.mark.replay
async def test_V01_replay_all_fixtures():
    paths = fixtures()
    assert paths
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
def test_V04_fixtures_show_every_item():
    shapes = [shape(load(path)) for path in fixtures()]
    missing = [item for item, shown in ITEMS.items() if not any(map(shown, shapes))]
    assert not missing, f"no recorded history shows: {missing}"
