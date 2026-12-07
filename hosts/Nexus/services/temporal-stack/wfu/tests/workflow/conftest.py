"""Module-scoped environments: one server (one clock) for the tests of a file
that run in a row in one process. Under xdist each TS2 test is a work unit of
its own (tests/conftest.py), so it may get a server to itself; a TS1 file
stays whole."""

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
