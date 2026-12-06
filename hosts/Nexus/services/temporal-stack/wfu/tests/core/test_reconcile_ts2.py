"""The real ensure_wait_workflows against a real server (TS2): search
attributes, no duplicate of a running key, a restart of a completed key,
and a per-key start failure."""

import os
from typing import Any

import pytest
import pytest_asyncio
from temporalio import workflow
from temporalio.client import Client
from temporalio.testing import ActivityEnvironment, WorkflowEnvironment
from temporalio.worker import UnsandboxedWorkflowRunner, Worker

from wfu import activities, api
from wfu.models import Condition, Phase, TagKey, WfuState

pytestmark = [
    pytest.mark.ts2,
    pytest.mark.asyncio(loop_scope="module"),
    pytest.mark.skipif(
        "WFU_TEMPORAL_CLI" not in os.environ, reason="WFU_TEMPORAL_CLI unset"
    ),
]


@workflow.defn(name=api.WAIT_FOR_UPSTREAM)
class StubWait:
    """Stands in for WaitForUpstream: runs until signalled."""

    def __init__(self) -> None:
        self.done = False

    @workflow.run
    async def run(self, key: TagKey, carried: WfuState | None = None) -> Phase:
        await workflow.wait_condition(lambda: self.done)
        return Phase.DONE

    @workflow.signal
    def finish(self) -> None:
        self.done = True


@pytest_asyncio.fixture(scope="module", loop_scope="module")
async def client():
    env = await WorkflowEnvironment.start_time_skipping_v2(
        dev_server_existing_path=os.environ["WFU_TEMPORAL_CLI"],
        dev_server_extra_args=[
            "--dynamic-config-value",
            "frontend.WorkflowTimeSkippingEnabled=true",
        ],
        search_attributes=[api.SA_STATE, api.SA_KEY],
    )
    async with env:
        async with Worker(
            env.client,
            task_queue=api.TASK_QUEUE,
            workflows=[StubWait],
            workflow_runner=UnsandboxedWorkflowRunner(),
        ):
            yield env.client


def key(n: int) -> TagKey:
    return TagKey(Condition.CLOSED, f"github.com/k/ts2/{n}")


async def ensure(client: Client, keys: list[TagKey]) -> int:
    return await ActivityEnvironment(client=client).run(
        activities.ensure_wait_workflows, keys
    )


async def test_K01_first_start_sets_search_attributes(client):
    assert await ensure(client, [key(1)]) == 1
    desc = await client.get_workflow_handle(key(1).workflow_id).describe()
    attrs = desc.typed_search_attributes
    assert attrs.get(api.SA_KEY) == key(1).key
    assert attrs.get(api.SA_STATE) == Phase.WAITING.value


async def test_K02_running_key_not_duplicated(client):
    await ensure(client, [key(2)])
    first = (await client.get_workflow_handle(key(2).workflow_id).describe()).run_id
    assert await ensure(client, [key(2)]) == 0
    assert (
        await client.get_workflow_handle(key(2).workflow_id).describe()
    ).run_id == first


async def test_I06_ensure_twice_zero_new_starts(client):
    keys = [key(6), key(7)]
    assert await ensure(client, keys) == 2
    assert await ensure(client, keys) == 0


async def test_K01_completed_key_started_again(client):
    await ensure(client, [key(3)])
    handle = client.get_workflow_handle(key(3).workflow_id)
    first = (await handle.describe()).run_id
    await handle.signal(StubWait.finish)
    assert await handle.result() == Phase.DONE
    assert await ensure(client, [key(3)]) == 1
    assert (await handle.describe()).run_id != first


class _FailingFor:
    """The real client, except that starting ``bad`` fails."""

    def __init__(self, client: Client, bad: str) -> None:
        self._client, self._bad = client, bad

    def __getattr__(self, name: str) -> Any:
        return getattr(self._client, name)

    async def start_workflow(self, *args: Any, id: str, **kwargs: Any) -> Any:
        if id == self._bad:
            raise RuntimeError("start refused")
        return await self._client.start_workflow(*args, id=id, **kwargs)


async def test_K03_one_start_failure_others_started(client):
    keys = [key(4), key(5), key(8)]
    started = await ensure(_FailingFor(client, key(5).workflow_id), keys)
    assert started == 2
    for k in (key(4), key(8)):
        assert (
            await client.get_workflow_handle(k.workflow_id).describe()
        ).status.name == "RUNNING"
    assert await ensure(client, keys) == 1  # the failed key starts on the next run
