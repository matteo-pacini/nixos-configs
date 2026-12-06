"""Cross-side RUN rows: a bundle made by core's real ``wfu.repo.prepare_bundle``
from the ``tests/fakes`` bare remote, fed to the real runner process (stub
claude CLI). Skipped where core's modules are not installed."""

import asyncio
import subprocess
from pathlib import Path

import pytest
from runner_harness import KEY, ORIGINAL, REMOVED, Runner, Source, request

repo = pytest.importorskip("wfu.repo")
gitremote = pytest.importorskip("tests.fakes.gitremote")

from wfu import github  # noqa: E402
from wfu.models import ClaudeStatus  # noqa: E402
from wfu.protocol import Result  # noqa: E402

pytestmark = pytest.mark.run

MESSAGE = "fix(nexus): drop the merged workaround"
REMOVE = [
    {"assistant": [{"type": "tool_use", "id": "t1", "name": "Edit", "input": {}}]},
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


@pytest.fixture
def remote(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """The fakes' bare remote with master seeded, and core's repo module
    pointed at it. Only the installation token is stubbed: a local-path
    remote ignores it."""
    root = tmp_path / "core"
    root.mkdir()
    remote = gitremote.Remote(root)
    for k, v in {
        "WFU_STATE_DIR": str(tmp_path / "wfu-state"),
        "WFU_REPO": "owner/nixos-configs",
        "WFU_APP_SLUG": "wfu-test",
        "WFU_BOT_USER_ID": "4242",
        "WFU_GIT_URL": str(remote.bare),
        "GIT_CONFIG_GLOBAL": "/dev/null",
    }.items():
        monkeypatch.setenv(k, v)

    async def token(permissions):
        return "test-token"

    monkeypatch.setattr(github, "token", token)
    monkeypatch.setattr(repo, "LOCK", asyncio.Lock())
    remote.commit(
        "master",
        {"host.nix": ORIGINAL, "AGENTS.md": "# Agent Instructions\n"},
        "chore(test): seed",
    )
    return remote


def bundle_refs(tmp_path: Path, bundle: bytes) -> list[str]:
    path = tmp_path / "core.bundle"
    path.write_bytes(bundle)
    heads = subprocess.run(
        ["git", "bundle", "list-heads", str(path)],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    return [line.split()[1] for line in heads.splitlines()]


async def test_P06_core_bundle_from_master_checks_out_base(
    runner: Runner, remote, tmp_path: Path
):
    base = remote.head("master")
    start, bundle = await repo.prepare_bundle(KEY, base, False)
    assert start == base
    assert bundle_refs(tmp_path, bundle) == ["refs/remotes/origin/master"]

    run = await runner.run(REMOVE, request(Source(tmp_path, base, bundle)), bundle)
    assert isinstance(run.final, Result), run.final
    assert run.final.status is ClaudeStatus.REMOVED
    assert "-  workaround = true;" in run.final.diff
    assert run.final.message == MESSAGE


async def test_P06_core_bundle_with_bot_branch_starts_at_its_head(
    runner: Runner, remote, tmp_path: Path
):
    base = remote.head("master")
    head = remote.commit(
        KEY.branch,
        {"host.nix": ORIGINAL + "# bot attempt 1\n"},
        "fix(nexus): attempt 1",
        who=gitremote.bot(github.bot_email()),
    )
    start, bundle = await repo.prepare_bundle(KEY, base, False)
    assert start == head != base
    assert set(bundle_refs(tmp_path, bundle)) == {
        "refs/remotes/origin/master",
        f"refs/remotes/origin/{KEY.branch}",
    }

    req = request(Source(tmp_path, base, bundle), start_sha=start)
    run = await runner.run(REMOVE, req, bundle)
    assert isinstance(run.final, Result), run.final
    assert "-# bot attempt 1" in run.final.diff
    assert "-  workaround = true;" in run.final.diff
