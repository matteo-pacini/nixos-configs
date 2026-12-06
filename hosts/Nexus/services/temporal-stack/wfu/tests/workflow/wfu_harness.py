"""Servers and a per-test driver for the workflow rows (design §8.1).

TS2: the dev server with per-workflow time skipping, started with skipping
off; tests advance one workflow's clock with ``Run.ff``. TS1: the Java test
server, whose clock moves while a result is awaited or ``env.sleep`` runs.

TS2 quirk (temporal-cli 1.10.1): when a run continues-as-new during
``Run.ff``, the new run's first workflow task is not in-flight work, so the
clock jumps to the fast-forward's target before it runs. A test that needs
several continued runs, or exact times across one, advances in steps no
longer than one loop iteration.
DEV-R: the plain dev server on a database file, killed and restarted. Each
harness skips its tests when its server binary's variable is unset.
"""

import asyncio
import os
from collections import Counter
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from typing import Any

import pytest
from temporalio.api.enums.v1 import EventType, IndexedValueType, PendingActivityState
from temporalio.api.operatorservice.v1 import AddSearchAttributesRequest
from temporalio.client import (
    Client,
    WorkflowExecutionStatus,
    WorkflowFailureError,
    WorkflowHandle,
    WorkflowHistory,
)
from temporalio.common import WorkflowIDConflictPolicy, WorkflowIDReusePolicy
from temporalio.service import RPCError
from temporalio.testing import TimeSkippingConfig, WorkflowEnvironment
from temporalio.worker import Replayer, Worker

from wfu import api
from wfu.models import Phase, TagKey, WfuState
from wfu.worker import workflow_runner
from wfu.workflows import Reconcile, WaitForUpstream
from wfu_world import World

CAN_SUGGEST_AT = 400
"""limit.historyCount.suggestContinueAsNew on TS2: low enough for C02/A03/N01
to see a suggestion, high enough that no other row does."""


def _binary(var: str) -> str:
    path = os.environ.get(var)
    if not path:
        pytest.skip(f"{var} is unset")
    return path


@asynccontextmanager
async def ts2(suggest_can: int = CAN_SUGGEST_AT) -> AsyncIterator[WorkflowEnvironment]:
    env = await WorkflowEnvironment.start_time_skipping_v2(
        ts_config=TimeSkippingConfig(enabled=False, max_session_skip_count=1_000_000),
        dev_server_existing_path=_binary("WFU_TEMPORAL_CLI"),
        dev_server_extra_args=[
            "--dynamic-config-value",
            "frontend.WorkflowTimeSkippingEnabled=true",
            "--dynamic-config-value",
            f"limit.historyCount.suggestContinueAsNew={suggest_can}",
        ],
        search_attributes=[api.SA_STATE, api.SA_KEY],
    )
    async with env:
        yield env


@asynccontextmanager
async def ts1() -> AsyncIterator[WorkflowEnvironment]:
    env = await WorkflowEnvironment.start_time_skipping(
        test_server_existing_path=_binary("WFU_TEST_SERVER")
    )
    async with env:
        await env.client.operator_service.add_search_attributes(
            AddSearchAttributesRequest(
                namespace=env.client.namespace,
                search_attributes={
                    key.name: IndexedValueType.INDEXED_VALUE_TYPE_KEYWORD
                    for key in (api.SA_STATE, api.SA_KEY)
                },
            )
        )
        yield env


@dataclass
class Facts:
    """What the workflow's histories (every run of the chain) show."""

    activities: Counter[str] = field(default_factory=Counter)
    timers: list[timedelta] = field(default_factory=list)
    continued: int = 0
    runs: int = 0


class Run:
    """Workers on both task queues serving ``world``'s fakes, and the key's
    workflow. Leaving the context terminates the workflow if it still runs,
    so the next test's World never sees it."""

    def __init__(
        self,
        env: WorkflowEnvironment,
        world: World,
        *,
        max_cached: int | None = None,
        workflows: list[type] | None = None,
    ) -> None:
        self.env = env
        self.world = world
        self.client: Client = env.client
        self.max_cached = max_cached
        self.workflows = workflows or [WaitForUpstream]
        self.first_run: str | None = None
        self.extra_ids: list[str] = []
        """Other workflows the test started, terminated with this one."""
        self._workers: list[Worker] = []
        self._tasks: list[asyncio.Task[None]] = []

    @property
    def key(self) -> TagKey:
        return self.world.key

    async def __aenter__(self) -> "Run":
        await self.start_workers()
        return self

    async def __aexit__(self, *exc: object) -> None:
        for workflow_id in [self.key.workflow_id, *self.extra_ids]:
            handle = self.client.get_workflow_handle(workflow_id)
            try:
                if (await handle.describe()).status == WorkflowExecutionStatus.RUNNING:
                    await handle.terminate("test over")
            except RPCError:
                pass
        await self.stop_workers()

    async def start_workers(self) -> None:
        acts = self.world.activities()
        claude = [a for a in acts if a.__name__ == "claude_edit"]
        rest = [a for a in acts if a.__name__ != "claude_edit"]
        extra: dict[str, Any] = {}
        if self.max_cached is not None:
            extra["max_cached_workflows"] = self.max_cached
        self._workers = [
            Worker(
                self.client,
                task_queue=api.TASK_QUEUE,
                workflows=[*self.workflows, Reconcile],
                activities=rest,
                workflow_runner=workflow_runner(),
                **extra,
            ),
            Worker(
                self.client,
                task_queue=api.CLAUDE_TASK_QUEUE,
                activities=claude,
                max_concurrent_activities=1,
            ),
        ]
        self._tasks = [asyncio.create_task(w.run()) for w in self._workers]

    async def stop_workers(self) -> None:
        for w in self._workers:
            await w.shutdown()
        await asyncio.gather(*self._tasks, return_exceptions=True)
        self._workers, self._tasks = [], []

    async def restart_workers(self) -> None:
        """Worker 1 stops and worker 2 takes over (a worker crash, R01-R09)."""
        await self.stop_workers()
        await self.start_workers()

    async def start(
        self, carried: WfuState | None = None, *, settle: bool = True
    ) -> WorkflowHandle[Any, Any]:
        handle = await self.client.start_workflow(
            WaitForUpstream.run,
            args=[self.key, carried],
            id=self.key.workflow_id,
            task_queue=api.TASK_QUEUE,
            id_reuse_policy=WorkflowIDReusePolicy.ALLOW_DUPLICATE,
            id_conflict_policy=WorkflowIDConflictPolicy.FAIL,
        )
        self.first_run = handle.first_execution_run_id
        if settle:
            await self.settle()
        return handle

    def handle(self) -> WorkflowHandle[Any, Any]:
        """The key's workflow, latest run (follows continue-as-new)."""
        return self.client.get_workflow_handle(self.key.workflow_id)

    async def settle(self, timeout: float = 30) -> None:
        """Wait until the latest run has ended, or waits on a timer with no
        task or activity in flight. A new run's first task can take a moment
        to be scheduled, so "nothing pending" alone is not enough."""
        loop = asyncio.get_running_loop()
        deadline = loop.time() + timeout
        while True:
            assert loop.time() < deadline, "workflow never settled"
            handle = self.handle()
            raw = (await handle.describe()).raw_description
            status = raw.workflow_execution_info.status
            if status == WorkflowExecutionStatus.CONTINUED_AS_NEW.value:
                await asyncio.sleep(0.05)
                continue
            if status != WorkflowExecutionStatus.RUNNING.value:
                return
            backing_off = raw.pending_activities and all(
                a.HasField("last_failure")
                and a.state == PendingActivityState.PENDING_ACTIVITY_STATE_SCHEDULED
                for a in raw.pending_activities
            )
            if backing_off and not raw.HasField("pending_workflow_task"):
                return
            if not raw.pending_activities and not raw.HasField("pending_workflow_task"):
                due: dict[int, datetime] = {}
                async for e in handle.fetch_history_events():
                    if e.event_type == EventType.EVENT_TYPE_TIMER_STARTED:
                        due[e.event_id] = (
                            e.event_time.ToDatetime(UTC)
                            + e.timer_started_event_attributes.start_to_fire_timeout.ToTimedelta()
                        )
                    elif e.event_type == EventType.EVENT_TYPE_TIMER_FIRED:
                        due.pop(e.timer_fired_event_attributes.started_event_id, None)
                    elif e.event_type == EventType.EVENT_TYPE_TIMER_CANCELED:
                        due.pop(
                            e.timer_canceled_event_attributes.started_event_id, None
                        )
                # A timer already due has yet to fire: not settled.
                now = await self.env.get_current_time(handle)
                if due and min(due.values()) > now:
                    return
            await asyncio.sleep(0.05)

    async def ff(self, duration: timedelta) -> None:
        """Advance the workflow's clock by ``duration`` and let it settle."""
        if self.env.supports_time_skipping_v2:
            before = await self.env.get_current_time(self.handle())
            reached = await self.env.fast_forward(self.handle(), duration)
            after = await self.env.get_current_time(self.handle())
            assert not reached or after - before >= duration, (before, after, reached)
        else:
            await self.env.sleep(duration)
        await self.settle()

    async def until(
        self, phase: Phase, step: timedelta = timedelta(hours=1), limit: int = 48
    ) -> WfuState:
        """Fast-forward in ``step``s until the workflow is in ``phase``."""
        for _ in range(limit):
            state = await self.state()
            if state.phase == phase:
                return state
            await self.ff(step)
        raise AssertionError(f"never reached {phase}: {await self.state()}")

    async def state(self) -> WfuState:
        for _ in range(100):
            try:
                return await self.handle().query(WaitForUpstream.state)
            except RPCError as err:
                if "not scheduled" not in str(err) and "not started" not in str(err):
                    raise
                await asyncio.sleep(0.05)
        raise AssertionError("state query never answered")

    async def phase(self) -> Phase:
        return (await self.state()).phase

    async def result(self, timeout: timedelta = timedelta(days=60)) -> Phase:
        """Fast-forward to the end and return the workflow's result."""
        if self.env.supports_time_skipping_v2:
            try:
                await self.env.fast_forward(self.handle(), timeout)
            except RPCError as err:
                if "already completed" not in str(err):
                    raise
        elif self.env.supports_time_skipping_v1:
            # A handle from get_workflow_handle does not unlock V1's clock
            # while awaiting the result; move the clock explicitly.
            await self.env.sleep(timedelta(days=1))
        return await asyncio.wait_for(self.handle().result(), 120)

    async def sa_state(self) -> str | None:
        desc = await self.handle().describe()
        return desc.typed_search_attributes.get(api.SA_STATE)

    async def histories(self) -> list[WorkflowHistory]:
        """Every run of the chain, first to latest, walked through the
        continue-as-new events."""
        out: list[WorkflowHistory] = []
        # A workflow the test did not start (Reconcile did): from its
        # current run.
        run_id: str | None = self.first_run or (await self.handle().describe()).run_id
        while run_id:
            history = await self.client.get_workflow_handle(
                self.key.workflow_id, run_id=run_id
            ).fetch_history()
            out.append(history)
            # Not necessarily the last event: time skipping can append its
            # own transition event after it.
            run_id = next(
                (
                    e.workflow_execution_continued_as_new_event_attributes.new_execution_run_id
                    for e in history.events
                    if e.event_type
                    == EventType.EVENT_TYPE_WORKFLOW_EXECUTION_CONTINUED_AS_NEW
                ),
                None,
            )
        return out

    async def inputs(self) -> list[WfuState | None]:
        """The state each run of the chain started with."""
        out: list[WfuState | None] = []
        for history in await self.histories():
            payloads = history.events[
                0
            ].workflow_execution_started_event_attributes.input.payloads
            [_, carried] = self.client.data_converter.payload_converter.from_payloads(
                list(payloads), [TagKey, WfuState | None]
            )
            out.append(carried)
        return out

    async def events(self, event_type: int) -> list[Any]:
        """Every event of ``event_type`` across the chain."""
        return [
            e
            for history in await self.histories()
            for e in history.events
            if e.event_type == event_type
        ]

    async def facts(self) -> Facts:
        facts = Facts()
        for history in await self.histories():
            facts.runs += 1
            for e in history.events:
                if e.event_type == EventType.EVENT_TYPE_ACTIVITY_TASK_SCHEDULED:
                    facts.activities[
                        e.activity_task_scheduled_event_attributes.activity_type.name
                    ] += 1
                elif e.event_type == EventType.EVENT_TYPE_TIMER_STARTED:
                    facts.timers.append(
                        e.timer_started_event_attributes.start_to_fire_timeout.ToTimedelta()
                    )
                elif (
                    e.event_type
                    == EventType.EVENT_TYPE_WORKFLOW_EXECUTION_CONTINUED_AS_NEW
                ):
                    facts.continued += 1
        return facts

    async def replay(self, workflow: type = WaitForUpstream) -> None:
        """(d): every run replays without nondeterminism."""
        replayer = Replayer(workflows=[workflow], workflow_runner=workflow_runner())
        histories = await self.histories()
        for history in histories:
            await replayer.replay_workflow(history)
        export = os.environ.get("WFU_EXPORT_HISTORIES")
        if export:
            test = os.environ["PYTEST_CURRENT_TEST"].split("::")[-1].split(" ")[0]
            test = test.replace("[", "-").replace("]", "")
            # The tail of the chain's first run id (UUIDv7: the head is a
            # timestamp) in the name, since a test may replay several chains.
            chain = histories[0].run_id[-12:]
            for i, history in enumerate(histories):
                name = f"{test}-{chain}-run{i}.json"
                with open(os.path.join(export, name), "w") as f:
                    f.write(history.to_json())

    async def check(
        self, phase: Phase, *, done: bool = False, replay_with: type = WaitForUpstream
    ) -> WfuState:
        """(a) + (d): the state, search attribute and (when ``done``) result
        are ``phase``; the histories replay."""
        if done:
            assert await self.result() == phase
            desc = await self.handle().describe()
            assert desc.typed_search_attributes.get(api.SA_STATE) == phase.value
            await self.replay(replay_with)
            return WfuState(self.key, phase=phase)
        state = await self.state()
        assert state.phase == phase, state
        assert await self.sa_state() == phase.value
        await self.replay(replay_with)
        return state


async def expect_failure(handle: WorkflowHandle[Any, Any]) -> BaseException:
    try:
        await handle.result()
    except WorkflowFailureError as err:
        return err.cause
    raise AssertionError("workflow did not fail")
