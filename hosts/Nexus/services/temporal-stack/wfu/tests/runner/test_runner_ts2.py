"""claude_edit's retry caps on a real server (TS2). Whether the busy and run
counters reach the next attempt depends on the server keeping a failed
attempt's last, throttled heartbeat, which ActivityEnvironment cannot show."""

import os
import sys
import uuid
from datetime import timedelta
from pathlib import Path

import pytest
import pytest_asyncio
from runner_harness import KEY, PROGRESS0, PROGRESS1, FakeRunner, result
from temporalio import workflow
from temporalio.exceptions import ActivityError, ApplicationError
from temporalio.testing import WorkflowEnvironment
from temporalio.worker import UnsandboxedWorkflowRunner, Worker

from wfu import api, errors, protocol, timing
from wfu.claude_relay import claude_edit
from wfu.models import ClaudeEditRequest

pytestmark = [
    pytest.mark.ts2,
    pytest.mark.asyncio(loop_scope="module"),
    pytest.mark.skipif(
        "WFU_TEMPORAL_CLI" not in os.environ, reason="WFU_TEMPORAL_CLI unset"
    ),
]

QUEUE = "runner-ts2"


@workflow.defn
class EditOnce:
    """Runs claude_edit with its production options; returns
    ``["ok", sessions]`` or ``[error type, non_retryable, details]``."""

    @workflow.run
    async def run(self, req: ClaudeEditRequest) -> list:
        try:
            outcome = await workflow.execute_activity(
                api.claude_edit, req, **api.activity_options(api.CLAUDE_EDIT)
            )
        except ActivityError as e:
            cause = e.cause
            assert isinstance(cause, ApplicationError)
            return [cause.type, cause.non_retryable, list(cause.details)]
        return ["ok", outcome.sessions_started]


@pytest_asyncio.fixture(scope="module", loop_scope="module")
async def client():
    env = await WorkflowEnvironment.start_time_skipping_v2(
        dev_server_existing_path=os.environ["WFU_TEMPORAL_CLI"],
        dev_server_extra_args=[
            "--dynamic-config-value",
            "frontend.WorkflowTimeSkippingEnabled=true",
        ],
    )
    async with env:
        runner = UnsandboxedWorkflowRunner()
        async with (
            Worker(
                env.client,
                task_queue=QUEUE,
                workflows=[EditOnce],
                workflow_runner=runner,
            ),
            Worker(
                env.client,
                task_queue=api.CLAUDE_TASK_QUEUE,
                activities=[claude_edit],
                max_concurrent_activities=1,
            ),
        ):
            yield env.client


async def edit(
    client, runner_socket: Path, monkeypatch, scripts: list, hold: bool = False
) -> tuple[list, FakeRunner]:
    monkeypatch.setattr(timing, "CLAUDE_EDIT_RETRY_FIRST", timedelta(milliseconds=50))
    monkeypatch.setenv("WFU_RUNNER_SOCKET", str(runner_socket))
    req = ClaudeEditRequest(
        key=KEY, attempt=1, job_id=str(uuid.uuid4()), base_sha="b" * 40
    )
    async with FakeRunner(runner_socket) as fake:
        fake.scripts = list(scripts)
        fake.hold = hold
        out = await client.execute_workflow(
            EditOnce.run, req, id=f"edit-{uuid.uuid4()}", task_queue=QUEUE
        )
    return out, fake


async def test_A12_ts2_busy_refusals_then_success(
    client, runner_socket, monkeypatch, core
):
    out, fake = await edit(
        client,
        runner_socket,
        monkeypatch,
        [None, None, None, PROGRESS0 + PROGRESS1 + result()],
    )
    assert out == ["ok", 1]
    assert fake.scripts == [] and len(fake.requests) == 1


async def test_A12_ts2_busy_cap_trips_across_server_retries(
    client, runner_socket, monkeypatch, core
):
    monkeypatch.setattr(timing, "CLAUDE_EDIT_MAX_BUSY", 3)
    out, fake = await edit(client, runner_socket, monkeypatch, [None] * 6)
    assert out == [errors.RUNNER_BUSY, True, [{"sessions_started": 0}]]
    assert len(fake.scripts) == 3


async def test_A07_ts2_run_cap_and_sessions_across_server_retries(
    client, runner_socket, monkeypatch, core
):
    crash = PROGRESS0 + PROGRESS1
    out, fake = await edit(client, runner_socket, monkeypatch, [crash] * 4)
    assert out == [
        errors.RUNNER_FAILED,
        True,
        [{"sessions_started": timing.CLAUDE_EDIT_MAX_RUNS}],
    ]
    assert len(fake.scripts) == 4 - timing.CLAUDE_EDIT_MAX_RUNS


async def test_G05_ts2_github_auth_failure_reaches_the_workflow_unretried(
    client, runner_socket, monkeypatch, core
):
    async def prepare_bundle(key, base_sha, fresh_base):
        core.calls.append(("prepare_bundle",))
        raise ApplicationError("token", type=errors.GITHUB_AUTH_FAILED)

    monkeypatch.setattr(sys.modules["wfu.repo"], "prepare_bundle", prepare_bundle)
    out, fake = await edit(client, runner_socket, monkeypatch, [])
    assert out[0] == errors.GITHUB_AUTH_FAILED
    assert core.calls == [("prepare_bundle",)]


async def test_A08_ts2_heartbeat_timeouts_hit_the_run_cap(
    client, runner_socket, monkeypatch, core
):
    # The runner goes silent after the session starts, and the server's
    # heartbeat timeout (1s) fires well before the relay's read deadline
    # (3 x 2s): every attempt ends as a timeout, never as RunnerFailed.
    monkeypatch.setattr(timing, "CLAUDE_EDIT_HEARTBEAT", timedelta(seconds=1))
    monkeypatch.setattr(timing, "RUNNER_HEARTBEAT", timedelta(seconds=2))
    stall = PROGRESS0 + PROGRESS1
    out, fake = await edit(client, runner_socket, monkeypatch, [stall] * 4, hold=True)
    assert out == [
        errors.RUNNER_FAILED,
        True,
        [{"sessions_started": timing.CLAUDE_EDIT_MAX_RUNS}],
    ]
    assert len(fake.requests) == timing.CLAUDE_EDIT_MAX_RUNS


async def test_A13_ts2_non_ascii_diff_is_policy_violation_not_payload_error(
    client, runner_socket, monkeypatch, core
):
    diff = "diff --git a/x b/x\n+" + "\u00e9" * (protocol.MAX_DIFF // 2 - 100) + "\n"
    assert len(diff.encode()) <= protocol.MAX_DIFF
    big = PROGRESS0 + PROGRESS1 + result(diff=diff)
    out, fake = await edit(client, runner_socket, monkeypatch, [big] * 4)
    assert out == [
        errors.POLICY_VIOLATION,
        False,
        [{"rules": ["diff_too_large"], "paths": [], "sessions_started": 1}],
    ]
    assert len(fake.requests) == 1
