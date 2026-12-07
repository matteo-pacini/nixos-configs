"""RUN rows: the real runner process over a socketpair, with a stub claude
CLI (``stub_claude.py``) playing scripted stream-json."""

import asyncio
import fcntl
import json
import os
import shutil
import signal
import socket
import struct
import time
from dataclasses import asdict
from datetime import UTC, datetime
from pathlib import Path

import pytest
from runner_harness import JOB_ID, REMOVED, Runner, Source, extend, git, request

from wfu import claude_relay, errors, protocol
from wfu.models import ClaudeStatus
from wfu.protocol import Failure, Result
from wfu.runner.session import TASK_RULES, deny_reason

pytestmark = pytest.mark.run

TOOL_USE = {
    "assistant": [{"type": "tool_use", "id": "t1", "name": "Edit", "input": {}}]
}
TEXT = {"assistant": [{"type": "text", "text": "working"}]}
MESSAGE = "fix(nexus): drop the merged workaround"
REMOVE = [
    TOOL_USE,
    {"write": {"path": "host.nix", "content": REMOVED}},
    {"mcp": {"tool": "git_commit", "args": {"message": MESSAGE}}},
    {
        "result": {
            "structured_output": {
                "status": "removed",
                "summary": "s",
                "risk_notes": "r",
            }
        }
    },
]
RESET = 1_800_000_000


def api_error(error: str | None, status: int | None = None, **result) -> list[dict]:
    step = {"assistant": [{"type": "text", "text": "API Error"}]}
    if error is not None:
        step["error"] = error
    return [
        step,
        {
            "result": {
                "is_error": True,
                "result": "API Error",
                "api_error_status": status,
                **result,
            }
        },
        {"exit": 1},
    ]


def failed(run, error_type: str, sessions: int) -> Failure:
    assert isinstance(run.final, Failure), run.final
    assert (run.final.error_type, run.final.sessions_started) == (error_type, sessions)
    return run.final


async def test_I09_same_job_id_twice_one_clean_result_each(
    runner: Runner, source: Source
):
    req = request(source)
    first = await runner.run(REMOVE, req, source.bundle)
    leftover = runner.state / "jobs" / JOB_ID / "repo"
    leftover.mkdir(parents=True)
    (leftover / "stale").write_text("from a killed job")
    second = await runner.run(REMOVE, req, source.bundle)

    for run in (first, second):
        assert isinstance(run.final, Result), run.final
        assert run.final.status is ClaudeStatus.REMOVED
        assert run.final.message == MESSAGE
        assert run.final.sessions_started == 1
        assert "-  workaround = true;" in run.final.diff
        assert "stale" not in run.final.diff
    assert first.final.diff == second.final.diff
    assert first.returncode == second.returncode == 0
    assert not (runner.state / "jobs").exists()
    assert [e["reply"].get("isError") for e in second.log if "mcp" in e] == [None]


async def test_A01_usage_limit_on_first_response_not_counted(
    runner: Runner, source: Source
):
    scenario = [
        {
            "emit": {
                "type": "rate_limit_event",
                "rate_limit_info": {
                    "status": "rejected",
                    "resetsAt": RESET,
                    "rateLimitType": "five_hour",
                },
            }
        },
        *api_error("rate_limit", 429),
    ]
    run = await runner.run(scenario, request(source), source.bundle)
    final = failed(run, errors.CLAUDE_USAGE_LIMIT, 0)
    assert final.reset_at == datetime.fromtimestamp(RESET, UTC)


async def test_A01_usage_limit_after_a_tool_call_counts(runner: Runner, source: Source):
    run = await runner.run(
        [TOOL_USE, *api_error("rate_limit", 429)], request(source), source.bundle
    )
    final = failed(run, errors.CLAUDE_USAGE_LIMIT, 1)
    assert final.reset_at is None


async def test_A04_dead_token_is_auth_failed(runner: Runner, source: Source):
    run = await runner.run(
        api_error("authentication_failed", 401), request(source), source.bundle
    )
    failed(run, errors.CLAUDE_AUTH_FAILED, 0)


async def test_A04_auth_failure_after_a_tool_call_counts(
    runner: Runner, source: Source
):
    run = await runner.run(
        [TOOL_USE, *api_error("authentication_failed", 401)],
        request(source),
        source.bundle,
    )
    failed(run, errors.CLAUDE_AUTH_FAILED, 1)


@pytest.mark.parametrize(
    ("error", "error_type"),
    [
        ("oauth_org_not_allowed", errors.CLAUDE_AUTH_FAILED),
        ("account_on_hold", errors.CLAUDE_BILLING),
        ("billing_error", errors.CLAUDE_BILLING),
    ],
)
async def test_A05_org_not_allowed_on_hold_billing(
    runner: Runner, source: Source, error: str, error_type: str
):
    run = await runner.run([TEXT, *api_error(error)], request(source), source.bundle)
    failed(run, error_type, 0)


@pytest.mark.parametrize(
    ("result", "error_type"),
    [
        ({"api_error_status": 401}, errors.CLAUDE_AUTH_FAILED),
        ({"api_error_status": 429}, errors.CLAUDE_USAGE_LIMIT),
        ({"subtype": "error_max_turns"}, errors.CLAUDE_BUDGET_EXCEEDED),
        ({"subtype": "error_during_execution"}, errors.RUNNER_FAILED),
    ],
)
async def test_A06_result_error_path_same_mapping(
    runner: Runner, source: Source, result: dict, error_type: str
):
    scenario = [TOOL_USE, {"result": {"is_error": True, **result}}, {"exit": 1}]
    run = await runner.run(scenario, request(source), source.bundle)
    failed(run, error_type, 1)


@pytest.mark.parametrize("subtype", ["error_max_turns", "error_max_budget_usd"])
async def test_A09_max_turns_and_budget_counted(
    runner: Runner, source: Source, subtype: str
):
    scenario = [TOOL_USE, {"result": {"is_error": True, "subtype": subtype}}]
    run = await runner.run(scenario, request(source), source.bundle)
    failed(run, errors.CLAUDE_BUDGET_EXCEEDED, 1)


def _gone(pid: int, timeout: float = 10) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        time.sleep(0.05)
    return False


async def _stall(runner: Runner, source: Source):
    """Start a runner whose session stalls; return it once the session's
    progress lines arrive."""
    proc, sock = runner.start([TOOL_USE, {"sleep": 120}])
    reader, writer = await asyncio.open_unix_connection(sock=sock)
    seen = asyncio.Event()
    task = asyncio.create_task(
        claude_relay.exchange(
            reader,
            writer,
            request(source),
            source.bundle,
            lambda n: n == 1 and seen.set(),
        )
    )
    await asyncio.wait_for(seen.wait(), 30)
    for _ in range(100):
        pids = [e["pid"] for e in runner.entries() if "pid" in e]
        if pids:
            return proc, writer, task, pids[0]
        await asyncio.sleep(0.05)
    raise AssertionError("stub CLI never started")


async def test_A07_relay_gone_kills_cli_and_retry_is_a_fresh_session(
    runner: Runner, source: Source
):
    proc, writer, task, cli_pid = await _stall(runner, source)
    task.cancel()
    writer.close()
    assert await asyncio.to_thread(_gone, cli_pid)
    assert await asyncio.to_thread(proc.wait, 10) == -signal.SIGKILL

    retry = await runner.run(REMOVE, request(source), source.bundle)
    assert isinstance(retry.final, Result)
    assert retry.final.sessions_started == 1
    (argv,) = [e["argv"] for e in retry.log if "argv" in e]
    assert not any(
        a.startswith(("--resume", "--continue", "--session-id")) for a in argv
    )


async def test_A15_runner_killed_at_runtime_max_counts_its_session(
    runner: Runner, source: Source
):
    proc, writer, task, cli_pid = await _stall(runner, source)
    os.killpg(proc.pid, signal.SIGTERM)
    with pytest.raises(claude_relay.Malformed) as e:
        await asyncio.wait_for(task, 30)
    writer.close()
    assert e.value.sessions == 1
    assert await asyncio.to_thread(_gone, cli_pid)


async def test_A12_runner_busy_while_the_lock_is_held(runner: Runner, source: Source):
    with open(runner.state / "lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        run = await runner.run(REMOVE, request(source), source.bundle)
    failed(run, errors.RUNNER_BUSY, 0)
    assert run.log == []


async def test_A13_truncated_bundle_frame(runner: Runner, source: Source):
    proc, sock = runner.start(REMOVE)
    line = json.dumps(asdict(request(source))).encode() + b"\n"
    sock.sendall(line + struct.pack(">Q", 100) + b"0123456789")
    sock.shutdown(socket.SHUT_WR)
    data = b""
    while chunk := await asyncio.to_thread(sock.recv, 65536):
        data += chunk
    sock.close()
    lines = [claude_relay.parse_line(raw + b"\n") for raw in data.splitlines()]
    assert lines[-1].error_type == errors.RUNNER_FAILED
    assert lines[-1].sessions_started == 0
    assert runner.entries() == []
    await asyncio.to_thread(proc.wait, 10)


async def test_A13_invalid_request_is_runner_failed(runner: Runner, source: Source):
    run = await runner.run(REMOVE, request(source, version=2), source.bundle)
    failed(run, errors.RUNNER_FAILED, 0)
    assert run.log == []


async def test_A13_schema_invalid_output_is_no_change(runner: Runner, source: Source):
    scenario = [TOOL_USE, {"result": {"structured_output": {"status": "done"}}}]
    run = await runner.run(scenario, request(source), source.bundle)
    failed(run, errors.CLAUDE_NO_CHANGE, 1)


async def test_A13_removed_without_a_commit_is_no_change(
    runner: Runner, source: Source
):
    scenario = [
        TOOL_USE,
        {"write": {"path": "host.nix", "content": REMOVED}},
        {
            "result": {
                "structured_output": {
                    "status": "removed",
                    "summary": "",
                    "risk_notes": "",
                }
            }
        },
    ]
    run = await runner.run(scenario, request(source), source.bundle)
    failed(run, errors.CLAUDE_NO_CHANGE, 1)


async def test_A11_cannot_remove_returns_no_diff(runner: Runner, source: Source):
    scenario = [
        TOOL_USE,
        {
            "result": {
                "structured_output": {
                    "status": "cannot_remove",
                    "summary": "no",
                    "risk_notes": "unsafe",
                }
            }
        },
    ]
    run = await runner.run(scenario, request(source), source.bundle)
    assert isinstance(run.final, Result)
    assert (run.final.status, run.final.diff, run.final.message) == (
        ClaudeStatus.CANNOT_REMOVE,
        "",
        "",
    )


async def test_A14_cli_options(runner: Runner, source: Source):
    run = await runner.run(REMOVE, request(source), source.bundle)
    (invocation,) = [e for e in run.log if "argv" in e]
    argv = invocation["argv"]

    def flag(name: str) -> str:
        return argv[argv.index(name) + 1]

    assert flag("--tools") == "Read,Edit,Write,Glob,Grep"
    assert "Bash" in flag("--disallowedTools").split(",")
    assert set(flag("--allowedTools").split(",")) == {
        "Read",
        "Edit",
        "Write",
        "Glob",
        "Grep",
        "mcp__wfu__git_status",
        "mcp__wfu__git_diff",
        "mcp__wfu__git_commit",
        "mcp__wfu__git_rm",
        "mcp__wfu__nixfmt_fix",
    }
    assert flag("--permission-mode") == "dontAsk"
    assert "--setting-sources=" in argv
    assert "--strict-mcp-config" in argv
    assert json.loads(flag("--mcp-config")) == {
        "mcpServers": {"wfu": {"type": "sdk", "name": "wfu"}}
    }
    assert json.loads(flag("--settings")) == {
        "permissions": {
            "blockReadsOutsideWorkingDirectories": True,
            "deny": ["Read(./.git/**)", "Edit(./.git/**)", "Read(./patches/**)"],
        }
    }
    assert (flag("--model"), flag("--effort")) == ("opus", "medium")
    assert (flag("--max-turns"), flag("--max-budget-usd")) == ("40", "5.0")
    assert json.loads(flag("--json-schema"))["required"] == [
        "status",
        "summary",
        "risk_notes",
    ]
    append = flag("--append-system-prompt")
    assert "Repo rules here." in append and "mcp__wfu__git_commit" in append
    assert "upstream ref outside backticks in the commit message" in append
    assert "mcp__wfu__git_rm without reading it" in append
    assert invocation["cwd"] == os.path.realpath(
        runner.state / "jobs" / JOB_ID / "repo"
    )
    assert invocation["env"]["HOME"] == str(runner.state / "jobs" / JOB_ID / "home")


async def test_A14_oauth_token_from_the_credential(
    runner: Runner, source: Source, tmp_path
):
    creds = tmp_path / "creds"
    creds.mkdir()
    (creds / "claude-oauth").write_text("oauth-test-token\n")
    runner.extra_env["CREDENTIALS_DIRECTORY"] = str(creds)
    run = await runner.run(REMOVE, request(source), source.bundle)
    (invocation,) = [e for e in run.log if "argv" in e]
    assert invocation["env"]["CLAUDE_CODE_OAUTH_TOKEN"] == "oauth-test-token"


DENIED = [
    ("Read", {"file_path": "/proc/self/environ"}),
    ("Read", {"file_path": "../../lock"}),
    ("Glob", {"pattern": "/**"}),
    ("Glob", {"pattern": "**/*", "path": "/"}),
    ("Grep", {"pattern": "x", "glob": "../*"}),
    ("Grep", {"pattern": "x", "path": ".git"}),
    ("Edit", {"file_path": ".git/config", "old_string": "a", "new_string": "b"}),
    ("Write", {"file_path": "link/secret", "content": ""}),
    ("Bash", {"command": "env"}),
    ("Write", {"file_path": "sub/.git/config", "content": ""}),
    ("Read", {"file_path": "patches/demo.patch"}),
    ("Grep", {"pattern": "x", "path": "patches"}),
]
ALLOWED = [
    ("Read", {"file_path": "host.nix"}),
    ("Grep", {"pattern": "x"}),
    ("Glob", {"pattern": "**/*.nix"}),
    ("mcp__wfu__git_status", {}),
    ("StructuredOutput", {"status": "removed"}),
]


async def test_A14_path_guard_through_the_sdk_hook(runner: Runner, source: Source):
    os.symlink("/proc/self", source.path / "link")
    git(source.path, "add", "link")
    git(source.path, "commit", "--quiet", "-m", "link")
    git(source.path, "bundle", "create", "--quiet", "../repo2.bundle", "--all")
    sha = git(source.path, "rev-parse", "HEAD").strip()
    bundle = (source.path.parent / "repo2.bundle").read_bytes()
    hooks = [{"hook": {"tool_name": t, "tool_input": i}} for t, i in DENIED + ALLOWED]
    run = await runner.run(
        [*hooks, *REMOVE[1:]], request(source, start_sha=sha, base_sha=sha), bundle
    )
    replies = [e["reply"] for e in run.log if "hook" in e]
    decisions = [
        (r.get("hookSpecificOutput") or {}).get("permissionDecision") for r in replies
    ]
    assert decisions == ["deny"] * len(DENIED) + [None] * len(ALLOWED)


async def test_A14_mcp_tools_fixed_argv(runner: Runner, source: Source):
    scenario = [
        {"write": {"path": "host.nix", "content": REMOVED}},
        {"mcp": {"tool": "git_status", "args": {}}},
        {"mcp": {"tool": "git_diff", "args": {}}},
        {"mcp": {"tool": "git_commit", "args": {"message": ""}}},
        {"mcp": {"tool": "nixfmt_fix", "args": {"paths": ["../x.nix"]}}},
        {"mcp": {"tool": "nixfmt_fix", "args": {"paths": ["--help"]}}},
        {"mcp": {"tool": "nixfmt_fix", "args": {"paths": [".git/config"]}}},
        *REMOVE[2:],
    ]
    if shutil.which("nixfmt"):
        scenario.insert(
            1, {"mcp": {"tool": "nixfmt_fix", "args": {"paths": ["host.nix"]}}}
        )
    run = await runner.run(scenario, request(source), source.bundle)
    replies = {}
    for e in run.log:
        if "mcp" in e:
            replies.setdefault(e["mcp"], []).append(e["reply"]["result"])
    status, diff = replies["git_status"][0], replies["git_diff"][0]
    assert status["content"][0]["text"] == " M host.nix\n"
    assert "-  workaround = true;" in diff["content"][0]["text"]
    assert replies["git_commit"][0]["isError"] is True
    assert replies["git_commit"][1].get("isError") is not True
    checks = replies["nixfmt_fix"][-3:]
    assert all(r["isError"] is True for r in checks)
    if shutil.which("nixfmt"):
        assert replies["nixfmt_fix"][0].get("isError") is not True
    assert isinstance(run.final, Result)


REJECTED = {
    "emit": {
        "type": "rate_limit_event",
        "rate_limit_info": {
            "status": "rejected",
            "resetsAt": RESET,
            "overageStatus": "allowed",
        },
    }
}


async def test_A01_rejection_continued_on_overage_then_max_turns_is_budget(
    runner: Runner, source: Source
):
    scenario = [
        REJECTED,
        TOOL_USE,
        {"result": {"is_error": True, "subtype": "error_max_turns"}},
        {"exit": 1},
    ]
    run = await runner.run(scenario, request(source), source.bundle)
    failed(run, errors.CLAUDE_BUDGET_EXCEEDED, 1)


async def test_A01_rejection_then_execution_error_without_a_tool_is_uncounted(
    runner: Runner, source: Source
):
    scenario = [
        REJECTED,
        {"result": {"is_error": True, "subtype": "error_during_execution"}},
        {"exit": 1},
    ]
    run = await runner.run(scenario, request(source), source.bundle)
    failed(run, errors.RUNNER_FAILED, 0)


async def test_A04_unreadable_credential_is_auth_failed_without_a_session(
    runner: Runner, source: Source, tmp_path
):
    runner.extra_env["CREDENTIALS_DIRECTORY"] = str(tmp_path / "no-creds")
    run = await runner.run(REMOVE, request(source), source.bundle)
    failed(run, errors.CLAUDE_AUTH_FAILED, 0)
    assert run.log == []


async def test_A13_second_commit_replaces_the_first(runner: Runner, source: Source):
    scenario = [
        TOOL_USE,
        {"write": {"path": "host.nix", "content": REMOVED + "# one\n"}},
        {"mcp": {"tool": "git_commit", "args": {"message": "fix(nexus): first"}}},
        {"write": {"path": "host.nix", "content": REMOVED}},
        {"write": {"path": "AGENTS.md", "content": "changed\n"}},
        {"mcp": {"tool": "git_commit", "args": {"message": MESSAGE}}},
        {"mcp": {"tool": "git_status", "args": {}}},
        REMOVE[-1],
    ]
    run = await runner.run(scenario, request(source), source.bundle)
    assert isinstance(run.final, Result), run.final
    assert run.final.message == MESSAGE
    assert "# one" not in run.final.diff
    assert "+changed" in run.final.diff and "-  workaround = true;" in run.final.diff


async def test_A13_binary_change_is_sent_as_a_binary_patch(
    runner: Runner, source: Source
):
    scenario = [
        TOOL_USE,
        {"write": {"path": "host.nix", "content": "bin\u0000ary\n"}},
        *REMOVE[2:],
    ]
    run = await runner.run(scenario, request(source), source.bundle)
    assert isinstance(run.final, Result), run.final
    assert "GIT binary patch" in run.final.diff


async def test_I09_job_leaves_only_the_lock(runner: Runner, source: Source):
    runner.extra_env["CLAUDE_CONFIG_DIR"] = str(runner.state / ".claude")
    run = await runner.run(REMOVE, request(source), source.bundle)
    assert isinstance(run.final, Result), run.final
    (invocation,) = [e for e in run.log if "argv" in e]
    home = runner.state / "jobs" / JOB_ID / "home"
    assert invocation["env"]["CLAUDE_CONFIG_DIR"] == str(home / ".claude")
    assert sorted(p.name for p in runner.state.iterdir()) == ["lock"]


async def test_A13_runner_refuses_a_diff_over_the_encoded_cap(
    runner: Runner, source: Source
):
    times = protocol.MAX_DIFF // 6 + 100
    assert 2 * times < protocol.MAX_DIFF
    scenario = [
        TOOL_USE,
        {"write": {"path": "host.nix", "content": "\u00e9", "repeat": times}},
        *REMOVE[2:],
    ]
    run = await runner.run(scenario, request(source), source.bundle)
    failed(run, errors.POLICY_VIOLATION, 1)


@pytest.mark.unit
@pytest.mark.parametrize(
    ("tool", "field", "value"),
    [
        ("Write", "file_path", "~/pwned.txt"),
        ("Write", "file_path", "~/../../../escaped-state.txt"),
        ("Read", "file_path", "~/../repo.bundle"),
        ("Edit", "file_path", "~/x/../../repo/host.nix"),
        ("Read", "file_path", "~root/.bashrc"),
        ("Read", "file_path", "~"),
        ("Grep", "path", "~/"),
        ("Glob", "path", "~"),
    ],
)
def test_A14_deny_reason_rejects_tilde_paths(tmp_path, tool, field, value):
    repo = os.path.realpath(tmp_path)
    assert deny_reason(repo, tool, {field: value}) is not None
    assert deny_reason(repo, tool, {field: "host.nix"}) is None
    assert deny_reason(repo, tool, {field: "dir/~x"}) is None


async def test_A12_busy_refusal_exits_cleanly_when_the_relay_closes(
    runner: Runner, source: Source
):
    # The runner lingers 1s at exit, so the relay's close lands while the
    # EOF watcher could still kill it.
    runner.launch_prefix = "import atexit, time; atexit.register(time.sleep, 1);"
    with open(runner.state / "lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        run = await runner.run(REMOVE, request(source), source.bundle)
    failed(run, errors.RUNNER_BUSY, 0)
    assert run.returncode == 0


async def test_A01_api_error_without_a_tool_call_is_uncounted(
    runner: Runner, source: Source
):
    run = await runner.run(
        api_error("server_error", 500), request(source), source.bundle
    )
    failed(run, errors.RUNNER_FAILED, 0)


async def test_A07_relay_gone_kills_the_cli_before_any_heartbeat_write(
    runner: Runner, source: Source
):
    # A heartbeat far beyond the deadline below: only the EOF watcher can
    # kill the CLI in time, not a failed heartbeat write.
    runner.heartbeat = 120
    proc, writer, task, cli_pid = await _stall(runner, source)
    task.cancel()
    writer.close()
    assert await asyncio.to_thread(_gone, cli_pid, 5)
    assert await asyncio.to_thread(proc.wait, 5) == -signal.SIGKILL


@pytest.mark.unit
@pytest.mark.parametrize(
    ("tool", "inputs", "denied"),
    [
        ("Write", {"file_path": "sub/.git/config"}, True),
        ("Edit", {"file_path": "a/b/.git/hooks/pre-commit"}, True),
        ("Grep", {"path": "vendor/.git"}, True),
        ("Read", {"file_path": "patches/x/002.patch"}, True),
        ("Grep", {"path": "patches"}, True),
        ("Write", {"file_path": "sub/.gitignore"}, False),
        ("Read", {"file_path": ".github/workflows/x.yml"}, False),
        ("Read", {"file_path": "overlays/patches.nix"}, False),
    ],
)
def test_A14_deny_reason_nested_git_and_patches(tmp_path, tool, inputs, denied):
    repo = os.path.realpath(tmp_path)
    assert (deny_reason(repo, tool, inputs) is not None) is denied


@pytest.mark.skipif(shutil.which("nixfmt") is None, reason="nixfmt not on PATH")
async def test_A14_nixfmt_fix_refuses_outside_and_symlinked_paths(
    runner: Runner, source: Source, tmp_path
):
    outside = tmp_path / "outside"
    outside.mkdir()
    unformatted = "{ a=1;\n}\n"
    (outside / "x.nix").write_text(unformatted)
    src = extend(source, {}, links={"link.nix": str(outside / "x.nix")})
    scenario = [
        {
            "mcp": {
                "tool": "nixfmt_fix",
                "args": {"paths": ["../../../../outside/x.nix"]},
            }
        },
        {"mcp": {"tool": "nixfmt_fix", "args": {"paths": ["link.nix"]}}},
        *REMOVE,
    ]
    run = await runner.run(
        scenario, request(src, start_sha=src.sha, base_sha=src.sha), src.bundle
    )
    replies = [e["reply"]["result"] for e in run.log if e.get("mcp") == "nixfmt_fix"]
    assert [r.get("isError") for r in replies] == [True, True]
    assert (outside / "x.nix").read_text() == unformatted


async def test_A14_git_rm_deletes_a_patch_without_showing_its_text(
    runner: Runner, source: Source
):
    src = extend(source, {"patches/demo.patch": "UPSTREAM-TEXT\n"})
    scenario = [
        TOOL_USE,
        {"mcp": {"tool": "git_rm", "args": {"paths": ["../x"]}}},
        {"mcp": {"tool": "git_rm", "args": {"paths": ["patches/demo.patch"]}}},
        {"write": {"path": "host.nix", "content": REMOVED}},
        {"mcp": {"tool": "git_diff", "args": {}}},
        *REMOVE[2:],
    ]
    run = await runner.run(
        scenario, request(src, start_sha=src.sha, base_sha=src.sha), src.bundle
    )
    rm = [e["reply"]["result"] for e in run.log if e.get("mcp") == "git_rm"]
    assert rm[0].get("isError") is True and rm[1].get("isError") is not True
    (diff_reply,) = [
        e["reply"]["result"] for e in run.log if e.get("mcp") == "git_diff"
    ]
    shown = diff_reply["content"][0]["text"]
    assert "deleted file mode" in shown and "UPSTREAM-TEXT" not in shown
    assert isinstance(run.final, Result), run.final
    assert "deleted file mode" in run.final.diff
    assert "-UPSTREAM-TEXT" in run.final.diff


@pytest.mark.unit
def test_A14_task_rules_quote_core_commit_message_lint():
    push = pytest.importorskip("wfu.push")
    assert f'"{push.MESSAGE_UPSTREAM_REF}"' in TASK_RULES


@pytest.fixture
def rm_repo(tmp_path):
    """A repository with the shapes git_rm must refuse, and its start SHA."""
    repo = tmp_path / "rm-repo"
    repo.mkdir()
    git(repo, "init", "--quiet")
    for path, text in {
        "a.nix": "a\n",
        "lib/l.nix": "l\n",
        "patches/a.patch": "p\n",
        "flake.nix": "f\n",
        ".github/w.yml": "w\n",
        "exec.sh": "e\n",
    }.items():
        (repo / path).parent.mkdir(parents=True, exist_ok=True)
        (repo / path).write_text(text)
    (repo / "exec.sh").chmod(0o755)
    os.symlink("a.nix", repo / "link.nix")
    git(repo, "add", ".")
    git(repo, "commit", "--quiet", "-m", "init")
    return os.path.realpath(repo), git(repo, "rev-parse", "HEAD").strip()


async def git_rm(repo: str, sha: str, home: str, paths: list[str]):
    from mcp import Client

    from wfu.runner.session import mcp_server

    async with Client(mcp_server(repo, home, sha)["instance"]) as client:
        return await client.call_tool("git_rm", {"paths": paths})


@pytest.mark.unit
@pytest.mark.parametrize(
    "path",
    [
        "*.nix",
        ":(glob)**/*.patch",
        ":(top)a.nix",
        ":/a.nix",
        "link.nix",
        "lib",
        "flake.nix",
        ".github/w.yml",
        "missing.nix",
    ],
)
async def test_A14_git_rm_refuses_globs_magic_links_dirs_and_denied(
    rm_repo, tmp_path, path
):
    repo, sha = rm_repo
    result = await git_rm(repo, sha, str(tmp_path), [path, "patches/a.patch"])
    assert result.is_error
    assert git(Path(repo), "status", "--porcelain") == ""


@pytest.mark.unit
async def test_A14_git_rm_removes_exact_regular_files(rm_repo, tmp_path):
    repo, sha = rm_repo
    result = await git_rm(repo, sha, str(tmp_path), ["patches/a.patch", "./exec.sh"])
    assert not result.is_error
    status = git(Path(repo), "status", "--porcelain").splitlines()
    assert sorted(status) == ["D  exec.sh", "D  patches/a.patch"]
