"""Temporal worker of the agent container.

Serves the Hello workflow and its greet activity on the "agent" task queue
of the Temporal frontend at $TEMPORAL_ADDRESS, namespace "default".
"""

import asyncio
import os
from datetime import timedelta

from temporalio import activity, workflow
from temporalio.client import Client
from temporalio.worker import Worker

TASK_QUEUE = "agent"


@activity.defn
async def greet(name: str) -> str:
    return f"Hello, {name}!"


@workflow.defn
class Hello:
    @workflow.run
    async def run(self, name: str) -> str:
        return await workflow.execute_activity(
            greet, name, start_to_close_timeout=timedelta(seconds=30)
        )


async def main() -> None:
    # Imported here, not at the top: Temporal's workflow sandbox re-imports
    # this module, and the SDK has no business inside it.
    import claude_agent_sdk

    print(f"claude_agent_sdk {claude_agent_sdk.__version__}", flush=True)
    client = await Client.connect(os.environ["TEMPORAL_ADDRESS"])
    worker = Worker(
        client, task_queue=TASK_QUEUE, workflows=[Hello], activities=[greet]
    )
    print(f"polling task queue {TASK_QUEUE}", flush=True)
    await worker.run()


if __name__ == "__main__":
    asyncio.run(main())
