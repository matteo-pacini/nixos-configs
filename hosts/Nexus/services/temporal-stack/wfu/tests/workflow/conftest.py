"""One server per test file (one clock): module-scoped environments."""

from collections.abc import AsyncIterator

import pytest_asyncio
from temporalio.testing import WorkflowEnvironment

from wfu_harness import ts1, ts2


@pytest_asyncio.fixture(scope="module", loop_scope="module")
async def ts2_env() -> AsyncIterator[WorkflowEnvironment]:
    async with ts2() as env:
        yield env


@pytest_asyncio.fixture(scope="module", loop_scope="module")
async def ts1_env() -> AsyncIterator[WorkflowEnvironment]:
    async with ts1() as env:
        yield env
