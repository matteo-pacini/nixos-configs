"""V04's CI side: .github/scripts/lint/histories.sh, run by repo-lint on
every PR, on a scratch repository with recorded histories at the base."""

import os
import subprocess
from collections.abc import Callable
from pathlib import Path

import pytest

pytestmark = pytest.mark.unit

HISTORIES = "hosts/Nexus/services/temporal-stack/wfu/tests/histories"
FIXTURE = f"{HISTORIES}/abc1234/test_C01-run0.json"
MANIFEST = f"{HISTORIES}/MANIFEST.sha256"
ENV = {
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@example.com",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@example.com",
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_CONFIG_NOSYSTEM": "1",
}


def script() -> str:
    return os.environ.get("WFU_HISTORIES_SH") or str(
        Path(__file__).resolve().parents[6] / ".github/scripts/lint/histories.sh"
    )


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", *args],
        cwd=repo,
        env=os.environ | ENV,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def write(repo: Path, path: str, text: str) -> None:
    (repo / path).parent.mkdir(parents=True, exist_ok=True)
    (repo / path).write_text(text)


def append(repo: Path, path: str, text: str) -> None:
    with open(repo / path, "a") as f:
        f.write(text)


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    git(tmp_path, "init", "-q", "-b", "master")
    write(tmp_path, FIXTURE, '{"events": []}\n')
    write(tmp_path, MANIFEST, "0" * 64 + "  abc1234/test_C01-run0.json\n")
    write(tmp_path, f"{HISTORIES}/README.md", "Recorded histories.\n")
    git(tmp_path, "add", "-A")
    git(tmp_path, "commit", "-q", "-m", "base")
    return tmp_path


def lint(repo: Path, change: Callable[[Path], None]) -> int:
    """histories.sh's exit code for ``change`` committed on a branch off the
    base commit."""
    git(repo, "checkout", "-q", "-b", "pr")
    change(repo)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "--allow-empty", "-m", "change")
    return subprocess.run(
        ["bash", script(), "master", "pr"], cwd=repo, env=os.environ | ENV
    ).returncode


@pytest.mark.parametrize(
    "change",
    [
        lambda r: append(r, FIXTURE, " "),
        lambda r: git(r, "rm", "-q", FIXTURE),
        lambda r: git(r, "mv", FIXTURE, FIXTURE + ".moved"),
        lambda r: write(r, MANIFEST, ""),
    ],
    ids=["modified", "deleted", "renamed", "manifest-line-removed"],
)
def test_V04_histories_lint_fails_on_a_rewritten_fixture(repo, change):
    assert lint(repo, change) == 1


@pytest.mark.parametrize(
    "change",
    [
        lambda r: (
            write(r, f"{HISTORIES}/def5678/test_C02-run0.json", "{}\n"),
            append(r, MANIFEST, "1" * 64 + "  def5678/test_C02-run0.json\n"),
        ),
        lambda r: append(r, f"{HISTORIES}/README.md", "More.\n"),
        lambda r: None,
    ],
    ids=["fixture-added", "readme-edited", "no-change"],
)
def test_V04_histories_lint_passes_appends(repo, change):
    assert lint(repo, change) == 0
