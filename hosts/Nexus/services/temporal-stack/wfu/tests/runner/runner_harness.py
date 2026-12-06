"""Fixtures and helpers of the runner tests (RUN, ACT, STUB-API)."""

import asyncio
import json
import os
import socket
import subprocess
import sys
import types
from dataclasses import dataclass, field
from pathlib import Path

import pytest

from wfu import claude_relay, protocol
from wfu.models import Condition, TagKey, TagSite
from wfu.protocol import RunnerRequest

KEY = TagKey(Condition.MERGED, "NixOS/nixpkgs#1")
JOB_ID = "0b1f2c3d-0000-4000-8000-000000000001"
HERE = Path(__file__).parent
LAUNCH = (
    "import datetime, wfu.timing as t;"
    "t.RUNNER_HEARTBEAT = datetime.timedelta(seconds=0.2);"
    "from wfu.runner import main; main()"
)
ORIGINAL = "{ pkgs, ... }:\n{\n  # the tag\n  workaround = true;\n  keep = 1;\n}\n"
REMOVED = "{ pkgs, ... }:\n{\n  keep = 1;\n}\n"


def git(cwd: Path, *args: str) -> str:
    env = {
        **os.environ,
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_AUTHOR_NAME": "t",
        "GIT_AUTHOR_EMAIL": "t@t",
        "GIT_COMMITTER_NAME": "t",
        "GIT_COMMITTER_EMAIL": "t@t",
    }
    return subprocess.run(
        ["git", *args], cwd=cwd, env=env, check=True, capture_output=True, text=True
    ).stdout


@dataclass
class Source:
    """A small repository and its bundle."""

    path: Path
    sha: str
    bundle: bytes


@pytest.fixture
def source(tmp_path: Path) -> Source:
    path = tmp_path / "source"
    path.mkdir()
    git(path, "init", "--quiet", "--initial-branch=master")
    (path / "AGENTS.md").write_text("# Agent Instructions\n\nRepo rules here.\n")
    (path / "host.nix").write_text(ORIGINAL)
    git(path, "add", ".")
    git(path, "commit", "--quiet", "-m", "init")
    git(path, "bundle", "create", "--quiet", "../repo.bundle", "--all")
    sha = git(path, "rev-parse", "HEAD").strip()
    return Source(path, sha, (tmp_path / "repo.bundle").read_bytes())


def request(src: Source, **kw) -> RunnerRequest:
    fields = dict(
        version=protocol.VERSION,
        job_id=JOB_ID,
        attempt=1,
        key=KEY,
        start_sha=src.sha,
        base_sha=src.sha,
        sites=[TagSite("host.nix", 3)],
        evidence="Upstream PR NixOS/nixpkgs#1 is merged.",
    )
    fields.update(kw)
    return RunnerRequest(**fields)


@pytest.fixture
def stub_cli(tmp_path: Path) -> Path:
    path = tmp_path / "claude"
    path.write_text(f"#!{sys.executable}\n" + (HERE / "stub_claude.py").read_text())
    path.chmod(0o755)
    return path


@dataclass
class Run:
    """One runner connection: its final line, the progress counts after the
    first line, and the stub's log entries."""

    final: object
    progress: list[int]
    log: list[dict]
    returncode: int | None


@dataclass
class Runner:
    tmp: Path
    cli: Path
    state: Path = field(init=False)

    def __post_init__(self) -> None:
        self.extra_env: dict[str, str] = {}
        self.state = self.tmp / "state"
        self.state.mkdir()
        self.log_path = self.tmp / "stub.log"

    def start(self, scenario: list[dict]) -> tuple[subprocess.Popen, socket.socket]:
        ours, theirs = socket.socketpair()
        env = {
            **os.environ,
            "STATE_DIRECTORY": str(self.state),
            "WFU_CLAUDE_BIN": str(self.cli),
            "STUB_SCENARIO": json.dumps(scenario),
            "STUB_LOG": str(self.log_path),
        }
        env.pop("CREDENTIALS_DIRECTORY", None)
        env.update(self.extra_env)
        proc = subprocess.Popen(
            [sys.executable, "-c", LAUNCH],
            stdin=theirs,
            stdout=theirs,
            env=env,
            start_new_session=True,
        )
        theirs.close()
        return proc, ours

    def entries(self) -> list[dict]:
        if not self.log_path.exists():
            return []
        return [json.loads(line) for line in self.log_path.read_text().splitlines()]

    async def run(self, scenario: list[dict], req: RunnerRequest, bundle: bytes) -> Run:
        logged = len(self.entries())
        proc, sock = self.start(scenario)
        reader, writer = await asyncio.open_unix_connection(
            sock=sock, limit=protocol.MAX_RESULT_LINE + 1
        )
        progress: list[int] = []
        try:
            final = await asyncio.wait_for(
                claude_relay.exchange(reader, writer, req, bundle, progress.append), 60
            )
        except claude_relay.Malformed as e:
            final = e
        finally:
            writer.close()
        code = await asyncio.to_thread(proc.wait, 30)
        return Run(final, progress, self.entries()[logged:], code)


@pytest.fixture
def runner(tmp_path: Path, stub_cli: Path) -> Runner:
    return Runner(tmp_path, stub_cli)


@dataclass
class FakeCore:
    """``wfu.repo`` and ``wfu.cifacts`` as the relay calls them."""

    start_sha: str = "a" * 40
    bundle: bytes = b"bundle"
    calls: list[tuple] = field(default_factory=list)
    facts: object = None


@pytest.fixture
def core(monkeypatch: pytest.MonkeyPatch) -> FakeCore:
    fake = FakeCore()

    async def prepare_bundle(key, base_sha, fresh_base):
        fake.calls.append(("prepare_bundle", key, base_sha, fresh_base))
        return fake.start_sha, fake.bundle

    async def prompt_context(key, start_sha):
        fake.calls.append(("prompt_context", key, start_sha))
        return [TagSite("host.nix", 3)], "Upstream PR NixOS/nixpkgs#1 is merged."

    async def fetch_facts(key, run_id, run_attempt):
        fake.calls.append(("fetch_facts", key, run_id, run_attempt))
        return fake.facts

    repo = types.ModuleType("wfu.repo")
    repo.prepare_bundle = prepare_bundle
    repo.prompt_context = prompt_context
    cifacts = types.ModuleType("wfu.cifacts")
    cifacts.fetch_facts = fetch_facts
    import wfu

    for name, module in (("repo", repo), ("cifacts", cifacts)):
        monkeypatch.setitem(sys.modules, f"wfu.{name}", module)
        monkeypatch.setattr(wfu, name, module, raising=False)
    return fake
