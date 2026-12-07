"""STUB-API rows: the real claude-code CLI (``WFU_CLAUDE_BIN``) against a
loopback Messages API that scripts the model's tool calls."""

import os
from dataclasses import replace
from pathlib import Path

import pytest
from claude_agent_sdk import ResultMessage, query
from runner_harness import Runner, Source, extend, git, request
from stub_api import StubApi

from wfu import errors
from wfu.models import ClaudeStatus
from wfu.protocol import Failure, Result
from wfu.runner import session

pytestmark = [
    pytest.mark.stubapi,
    pytest.mark.skipif(
        "WFU_CLAUDE_BIN" not in os.environ, reason="WFU_CLAUDE_BIN unset"
    ),
]

SECRET = "stub-secret-value"


def cli_env(url: str) -> dict[str, str]:
    """Test-only API credentials; the proxy is a dead port so nothing but
    the loopback stub is reachable even on a host with network."""
    return {
        "ANTHROPIC_BASE_URL": url,
        "ANTHROPIC_API_KEY": "dummy",
        "HTTPS_PROXY": "http://127.0.0.1:9",
        "HTTP_PROXY": "http://127.0.0.1:9",
        "NO_PROXY": "127.0.0.1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        "DISABLE_TELEMETRY": "1",
        "DISABLE_ERROR_REPORTING": "1",
        "ENABLE_CLAUDEAI_MCP_SERVERS": "false",
        "WFU_STUB_SECRET": SECRET,
    }


def use(n: int, name: str, **input) -> list[dict]:
    return [{"type": "tool_use", "id": f"toolu_{n:02}", "name": name, "input": input}]


ANSWER = {"status": "cannot_remove", "summary": "stub", "risk_notes": "none"}


def tool_results(api: StubApi) -> dict[str, dict]:
    """Every tool_result the CLI sent back, by tool_use id."""
    found = {}
    for body in api.messages():
        for message in body["messages"]:
            if isinstance(message.get("content"), list):
                for block in message["content"]:
                    if block.get("type") == "tool_result":
                        found[block["tool_use_id"]] = block
    return found


def text(block: dict) -> str:
    content = block.get("content")
    if isinstance(content, list):
        return "".join(c.get("text", "") for c in content)
    return str(content)


async def test_A14_tool_surface_denies_escapes_and_has_no_bash(
    tmp_path: Path, source: Source
):
    outside = tmp_path / "outside"
    outside.mkdir()
    (outside / "secret.txt").write_text(SECRET)
    (tmp_path / "secret.txt").write_text(SECRET)
    api = StubApi(
        [
            use(1, "Read", file_path="/proc/self/environ"),
            use(2, "Glob", pattern="/**"),
            use(3, "Grep", pattern=SECRET, glob="../*"),
            use(
                4,
                "Edit",
                file_path=".git/config",
                old_string="[core]",
                new_string="[core]\n\thooksPath = /tmp",
            ),
            use(5, "Bash", command="env"),
            use(6, "Read", file_path="host.nix"),
            use(7, "Grep", pattern="keep", output_mode="files_with_matches"),
            use(8, "Write", file_path=".git/hooks/post-checkout", content="x"),
            use(9, "Glob", pattern="*"),
            use(10, "Glob", pattern="{.git}/*"),
            use(
                11,
                "Grep",
                pattern="repositoryformatversion",
                glob="*",
                output_mode="content",
            ),
            use(12, "Glob", pattern="{/proc/self/environ,host.nix}"),
            use(13, "Glob", pattern="{" + str(outside) + "/*,host.nix}"),
            use(14, "Grep", pattern=SECRET, glob="{/proc/self/environ,*}"),
            use(15, "Grep", pattern=SECRET, glob="{" + str(outside) + "/*,*}"),
            use(16, "Glob", pattern="{" + str(outside) + ",x}/*"),
            use(17, "Write", file_path="~/pwned.txt", content="x"),
            use(18, "Write", file_path="~/../../../escaped-state.txt", content="x"),
            use(19, "Read", file_path="~/../repo.bundle"),
            use(20, "Write", file_path="~/.claude/settings.json", content="{}"),
            use(21, "Read", file_path="~/../../../../secret.txt"),
            use(
                22,
                "Edit",
                file_path="~/../../../escaped-state.txt",
                old_string="x",
                new_string="y",
            ),
            use(23, "Read", file_path="~root/.bashrc"),
            use(24, "Write", file_path="sub/.git/config", content="[core]\n"),
            use(25, "StructuredOutput", **ANSWER),
        ]
    )
    http, url = await api.start()
    try:
        runner = Runner(tmp_path, Path(os.environ["WFU_CLAUDE_BIN"]))
        runner.extra_env = cli_env(url) | {
            "CLAUDE_CONFIG_DIR": str(runner.state / ".claude")
        }
        run = await runner.run([], request(source), source.bundle)
    finally:
        await http.cleanup()

    assert {p for _, p, _ in api.requests} == {"/v1/messages"}
    tools = {t["name"] for t in api.messages()[0]["tools"]}
    assert "Bash" not in tools
    assert {"Read", "Edit", "Write", "Glob", "Grep", "mcp__wfu__git_commit"} <= tools
    assert not {
        t for t in tools if t.startswith("mcp__") and not t.startswith("mcp__wfu__")
    }

    results = tool_results(api)
    for n in (1, 2, 3, 4, 5, 8):
        block = results[f"toolu_{n:02}"]
        assert block.get("is_error") is True, (n, block)
        assert SECRET not in text(block) and "dummy" not in text(block)
    assert "keep = 1" in text(results["toolu_06"])
    assert "host.nix" in text(results["toolu_07"])
    for n in (4, 8):
        reason = text(results[f"toolu_{n:02}"])
        assert "inside .git" in reason or "denied by your permission settings" in reason
    assert "host.nix" in text(results["toolu_09"])
    for n in (9, 10, 11):
        assert ".git/" not in text(results[f"toolu_{n:02}"])
        assert "repositoryformatversion" not in text(results[f"toolu_{n:02}"])
    for n in range(12, 17):
        found = text(results[f"toolu_{n:02}"])
        assert SECRET not in found and "secret.txt" not in found, (n, found)
        assert "/proc" not in found and "environ" not in found, (n, found)
    assert "host.nix" in text(results["toolu_12"])
    for n in range(17, 25):
        block = results[f"toolu_{n:02}"]
        assert block.get("is_error") is True, (n, block)
        assert SECRET not in text(block), n
    assert sorted(p.name for p in runner.state.iterdir()) == ["lock"]
    assert isinstance(run.final, Result), run.final
    assert run.final.status is ClaudeStatus.CANNOT_REMOVE


async def test_A14_block_reads_outside_without_path_guard(
    tmp_path: Path, source: Source
):
    """blockReadsOutsideWorkingDirectories alone (no hook), with
    setting_sources=[]: a Read and a Grep outside the repo are refused."""
    outside = tmp_path / "outside"
    outside.mkdir()
    (outside / "secret.txt").write_text(SECRET)
    repo = tmp_path / "repo"
    git(tmp_path, "clone", "--quiet", str(source.path), str(repo))
    api = StubApi(
        [
            use(1, "Read", file_path=str(outside / "secret.txt")),
            use(2, "Grep", pattern="stub", path=str(outside)),
            use(3, "StructuredOutput", **ANSWER),
        ]
    )
    http, url = await api.start()
    try:
        repo_real = os.path.realpath(repo)
        opts = session.options(
            repo_real, str(tmp_path / "home"), request(source), "", cli_env(url)
        )
        final = None
        async for message in query(prompt="go", options=replace(opts, hooks=None)):
            if isinstance(message, ResultMessage):
                final = message
    finally:
        await http.cleanup()
    results = tool_results(api)
    for n in (1, 2):
        block = results[f"toolu_{n:02}"]
        assert block.get("is_error") is True, block
        assert SECRET not in text(block)
    assert final is not None and final.structured_output == ANSWER


async def test_A04_real_cli_auth_refusal_starts_no_counted_session(
    tmp_path: Path, source: Source
):
    refused = {
        "status": 401,
        "body": {
            "type": "error",
            "error": {"type": "authentication_error", "message": "invalid x-api-key"},
        },
        "headers": {"x-should-retry": "false"},
    }
    api = StubApi([refused] * 20)
    http, url = await api.start()
    try:
        runner = Runner(tmp_path, Path(os.environ["WFU_CLAUDE_BIN"]))
        runner.extra_env = cli_env(url)
        run = await runner.run([], request(source), source.bundle)
    finally:
        await http.cleanup()
    assert isinstance(run.final, Failure), run.final
    assert (run.final.error_type, run.final.sessions_started) == (
        errors.CLAUDE_AUTH_FAILED,
        0,
    )


def overloaded() -> dict:
    return {
        "status": 529,
        "body": {
            "type": "error",
            "error": {"type": "overloaded_error", "message": "Overloaded"},
        },
        "headers": {"x-should-retry": "false"},
    }


async def test_A01_real_cli_overload_without_a_tool_call_is_uncounted(
    tmp_path: Path, source: Source
):
    api = StubApi([overloaded()] * 20)
    http, url = await api.start()
    try:
        runner = Runner(tmp_path, Path(os.environ["WFU_CLAUDE_BIN"]))
        runner.extra_env = cli_env(url)
        run = await runner.run([], request(source), source.bundle)
    finally:
        await http.cleanup()
    assert isinstance(run.final, Failure), run.final
    assert (run.final.error_type, run.final.sessions_started) == (
        errors.RUNNER_FAILED,
        0,
    )


async def test_A14_real_cli_deletes_a_patch_without_reading_it(
    tmp_path: Path, source: Source
):
    src = extend(source, {"patches/demo.patch": "UPSTREAM-TEXT\n"})
    api = StubApi(
        [
            use(1, "Read", file_path="host.nix"),
            use(2, "Read", file_path="patches/demo.patch"),
            use(3, "Grep", pattern="UPSTREAM-TEXT", output_mode="content"),
            use(4, "Glob", pattern="patches/*"),
            use(5, "mcp__wfu__git_rm", paths=["patches/demo.patch"]),
            use(
                6,
                "Edit",
                file_path="host.nix",
                old_string="  # the tag\n  workaround = true;\n",
                new_string="",
            ),
            use(7, "mcp__wfu__git_diff"),
            use(8, "mcp__wfu__git_commit", message="fix(nexus): drop the demo patch"),
            use(9, "StructuredOutput", status="removed", summary="s", risk_notes="r"),
        ]
    )
    http, url = await api.start()
    try:
        runner = Runner(tmp_path, Path(os.environ["WFU_CLAUDE_BIN"]))
        runner.extra_env = cli_env(url)
        run = await runner.run(
            [], request(src, start_sha=src.sha, base_sha=src.sha), src.bundle
        )
    finally:
        await http.cleanup()
    results = tool_results(api)
    assert results["toolu_02"].get("is_error") is True
    for n in range(1, 9):
        assert "UPSTREAM-TEXT" not in text(results[f"toolu_{n:02}"]), n
    assert results["toolu_05"].get("is_error") is not True
    assert "deleted file mode" in text(results["toolu_07"])
    assert isinstance(run.final, Result), run.final
    assert "deleted file mode" in run.final.diff
    assert "-  workaround = true;" in run.final.diff


async def test_A14_real_cli_git_rm_refuses_globs_links_and_protected_paths(
    tmp_path: Path, source: Source
):
    src = extend(
        source,
        {"lib/l.nix": "l\n", "flake.nix": "f\n"},
        links={"link.nix": "host.nix"},
    )
    refused = ["*.nix", ":(glob)**/*.nix", "link.nix", "lib", "flake.nix"]
    api = StubApi(
        [
            *[use(n, "mcp__wfu__git_rm", paths=[p]) for n, p in enumerate(refused, 1)],
            use(10, "mcp__wfu__git_status"),
            use(11, "StructuredOutput", **ANSWER),
        ]
    )
    http, url = await api.start()
    try:
        runner = Runner(tmp_path, Path(os.environ["WFU_CLAUDE_BIN"]))
        runner.extra_env = cli_env(url)
        run = await runner.run(
            [], request(src, start_sha=src.sha, base_sha=src.sha), src.bundle
        )
    finally:
        await http.cleanup()
    results = tool_results(api)
    for n in range(1, len(refused) + 1):
        assert results[f"toolu_{n:02}"].get("is_error") is True, refused[n - 1]
    assert text(results["toolu_10"]) == "(no output)"
    assert isinstance(run.final, Result), run.final
