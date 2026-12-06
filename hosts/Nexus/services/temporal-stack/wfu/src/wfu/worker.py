"""The wfu-worker process (design §3).

Connects to the Temporal frontend at $TEMPORAL_ADDRESS, namespace
``api.NAMESPACE``; sets the namespace's retention, registers the search
attributes and creates or updates the reconcile schedule; then runs two
workers: queue ``wfu`` (both workflows and every activity but claude_edit)
and queue ``wfu-claude`` (claude_edit, one at a time).
"""

import asyncio
import os

from google.protobuf.duration_pb2 import Duration
from temporalio.api.enums.v1 import IndexedValueType
from temporalio.api.namespace.v1 import NamespaceConfig
from temporalio.api.operatorservice.v1 import (
    AddSearchAttributesRequest,
    ListSearchAttributesRequest,
)
from temporalio.api.workflowservice.v1 import UpdateNamespaceRequest
from temporalio.client import (
    Client,
    Schedule,
    ScheduleActionStartWorkflow,
    ScheduleAlreadyRunningError,
    ScheduleIntervalSpec,
    ScheduleOverlapPolicy,
    SchedulePolicy,
    ScheduleSpec,
    ScheduleUpdate,
    ScheduleUpdateInput,
)
from temporalio.worker import Worker
from temporalio.worker.workflow_sandbox import (
    SandboxedWorkflowRunner,
    SandboxRestrictions,
)

from wfu import api, timing
from wfu.workflows import Reconcile, WaitForUpstream


def workflow_runner() -> SandboxedWorkflowRunner:
    """The sandbox both production and tests run the workflows in.

    ``wfu.timing`` is passed through so that patching it reaches running
    workflows; ``wfu.models`` and ``wfu.errors`` so that their datetime
    fields are the real ``datetime``, which the converter requires.
    """
    return SandboxedWorkflowRunner(
        restrictions=SandboxRestrictions.default.with_passthrough_modules(
            "wfu.timing", "wfu.models", "wfu.errors"
        )
    )


async def ensure_namespace(client: Client) -> None:
    """Set the namespace's retention to ``timing.NAMESPACE_RETENTION`` and
    register ``api.SA_STATE`` and ``api.SA_KEY``; both are idempotent."""
    retention = Duration()
    retention.FromTimedelta(timing.NAMESPACE_RETENTION)
    await client.workflow_service.update_namespace(
        UpdateNamespaceRequest(
            namespace=client.namespace,
            config=NamespaceConfig(workflow_execution_retention_ttl=retention),
        )
    )
    existing = await client.operator_service.list_search_attributes(
        ListSearchAttributesRequest(namespace=client.namespace)
    )
    missing = {
        key.name: IndexedValueType.INDEXED_VALUE_TYPE_KEYWORD
        for key in (api.SA_STATE, api.SA_KEY)
        if key.name not in existing.custom_attributes
    }
    if missing:
        await client.operator_service.add_search_attributes(
            AddSearchAttributesRequest(
                namespace=client.namespace, search_attributes=missing
            )
        )


def reconcile_schedule() -> Schedule:
    return Schedule(
        action=ScheduleActionStartWorkflow(
            api.RECONCILE, id=api.RECONCILE_SCHEDULE_ID, task_queue=api.TASK_QUEUE
        ),
        spec=ScheduleSpec(intervals=[ScheduleIntervalSpec(every=timing.RECONCILE_INTERVAL)]),
        policy=SchedulePolicy(overlap=ScheduleOverlapPolicy.SKIP),
    )


async def ensure_schedule(client: Client) -> None:
    """Create the reconcile schedule, or update an existing one to
    ``reconcile_schedule()``."""
    schedule = reconcile_schedule()
    try:
        await client.create_schedule(api.RECONCILE_SCHEDULE_ID, schedule)
    except ScheduleAlreadyRunningError:

        def update(_: ScheduleUpdateInput) -> ScheduleUpdate:
            return ScheduleUpdate(schedule=schedule)

        await client.get_schedule_handle(api.RECONCILE_SCHEDULE_ID).update(update)


async def run(client: Client) -> None:
    """Prepare the namespace and schedule, then run both workers until
    cancelled."""
    # Imported here so that importing this module (tests, the sandbox) does
    # not pull in the GitHub and runner stacks.
    from wfu.activities import ACTIVITIES
    from wfu.claude_relay import claude_edit

    await ensure_namespace(client)
    await ensure_schedule(client)
    main = Worker(
        client,
        task_queue=api.TASK_QUEUE,
        workflows=[WaitForUpstream, Reconcile],
        activities=ACTIVITIES,
        workflow_runner=workflow_runner(),
    )
    claude = Worker(
        client,
        task_queue=api.CLAUDE_TASK_QUEUE,
        activities=[claude_edit],
        max_concurrent_activities=1,
    )
    await asyncio.gather(main.run(), claude.run())


def main() -> None:
    async def connect_and_run() -> None:
        client = await Client.connect(
            os.environ["TEMPORAL_ADDRESS"], namespace=api.NAMESPACE
        )
        await run(client)

    asyncio.run(connect_and_run())
