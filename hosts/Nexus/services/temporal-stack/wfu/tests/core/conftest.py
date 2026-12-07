import asyncio
import os
import shutil
from datetime import UTC, datetime
from pathlib import Path

import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from temporalio.testing import ActivityEnvironment

from tests.fakes.gitremote import Remote, bot
from tests.fakes.hub import Hub
from wfu import github, records, repo, tags
from wfu.models import Condition, PushRequest, TagKey

W = tags.WAIT_MARKER
REPO = "owner/repo"
LOCK_NIXPKGS = "1" * 40
LOCK_MASTER = "2" * 40
BOT_EMAIL = "4242+wfu-test[bot]@users.noreply.github.com"
KEY = TagKey(Condition.MERGED, "github.com/up/stream/1")
OTHER = TagKey(Condition.CLOSED, "github.com/other/repo/2")

A_NIX = f"""{{ pkgs, ... }}:
{{
  # Pin foo until upstream fixes it.
  # {W} merged: up/stream#1
  foo = pkgs.foo.overrideAttrs {{ doCheck = false; }};
  bar = 1;
}}
"""
A_NIX_REMOVED = """{ pkgs, ... }:
{
  bar = 1;
}
"""
B_NIX = f"""{{ pkgs, ... }}:
{{
  # {W} closed: https://github.com/other/repo/issues/2
  baz = pkgs.baz;
  # {W} manual: none (checked 2026-01-01)
  qux = 2;
}}
"""
MESSAGE = "fix(overlays): drop the foo pin\n\nThe upstream fix is merged.\n"


def parity_path(env: str, rel: str) -> Path:
    # The repo root only in a checkout; the Nix check sets every env.
    return Path(os.environ.get(env) or Path(__file__).resolve().parents[7] / rel)


def lock_json(nixpkgs: str = LOCK_NIXPKGS, master: str = LOCK_MASTER) -> str:
    return (
        '{"nodes": {"root": {"inputs": {"nixpkgs": "nixpkgs_2", "nixpkgs-master": "nixpkgs-master"}},'
        f' "nixpkgs_2": {{"locked": {{"rev": "{nixpkgs}"}}}},'
        f' "nixpkgs-master": {{"locked": {{"rev": "{master}"}}}}}}, "root": "root", "version": 7}}\n'
    )


class World:
    def __init__(self, tmp: Path, hub: Hub, remote: Remote) -> None:
        self.tmp = tmp
        self.hub = hub
        self.remote = remote
        self.env = ActivityEnvironment()
        self.heartbeats: list = []
        self.env.on_heartbeat = lambda *a: self.heartbeats.append(a)
        self.base = remote.head("master")

    async def run(self, fn, *args):
        return await self.env.run(fn, *args)

    def bot(self):
        return bot(BOT_EMAIL)

    def advance_master(self, n: int) -> str:
        for i in range(n):
            sha = self.remote.commit(
                "master",
                {f"docs/n{i}.txt": f"{self.remote.ts}\n"},
                "docs(test): advance",
            )
        return sha

    def req(self, **kw) -> PushRequest:
        start = kw.pop("start_sha", self.base)
        args = dict(
            key=KEY,
            attempt=1,
            job_id="job-1",
            base_sha=self.base,
            start_sha=start,
            diff=kw.pop("diff", None)
            or self.remote.diff(start, {"overlays/a.nix": A_NIX_REMOVED}),
            message=MESSAGE,
            commit_ts=datetime(2026, 12, 1, tzinfo=UTC),
            expected_remote=None,
        )
        return PushRequest(**(args | kw))

    def upstream_merged(self, merged: bool = True, state: str = "closed") -> None:
        self.hub.issues[("up/stream", 1)] = {
            "number": 1,
            "state": state,
            "pull_request": {},
        }
        self.hub.pulls[("up/stream", 1)] = {
            "number": 1,
            "state": state,
            "merged": merged,
            "merge_commit_sha": "a" * 40,
            "head": {"sha": "b" * 40, "ref": "x"},
        }


@pytest.fixture
async def world(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    creds = tmp_path / "creds"
    creds.mkdir()
    (creds / "github-app-key").write_bytes(
        key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.TraditionalOpenSSL,
            serialization.NoEncryption(),
        )
    )
    public = key.public_key().public_bytes(
        serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo
    )
    hub = Hub(public, "Iv1.test", REPO)
    await hub.start()
    remote = Remote(tmp_path)
    hub.branch_head = lambda b: remote.head(b) or "0" * 40
    for k, v in {
        "WFU_STATE_DIR": str(tmp_path / "state"),
        "WFU_REPO": REPO,
        "WFU_APP_SLUG": "wfu-test",
        "WFU_BOT_USER_ID": "4242",
        "GITHUB_APP_CLIENT_ID": "Iv1.test",
        "CREDENTIALS_DIRECTORY": str(creds),
        "WFU_TRACKING_ISSUE": "590",
        "WFU_GIT_URL": str(remote.bare),
        "GIT_CONFIG_GLOBAL": "/dev/null",
    }.items():
        monkeypatch.setenv(k, v)
    monkeypatch.setattr(github, "ORIGINS", hub.origins())
    monkeypatch.setattr(github, "_tokens", {})
    monkeypatch.setattr(repo, "LOCK", asyncio.Lock())
    monkeypatch.setattr(records, "_key_locks", type(records._key_locks)(asyncio.Lock))
    monkeypatch.setattr(records, "_render_lock", asyncio.Lock())
    commits_sh = parity_path(
        "WFU_COMMITS_SH", ".github/scripts/lint/commits.sh"
    ).read_text()
    remote.commit(
        "master",
        {
            "flake.lock": lock_json(),
            ".github/scripts/lint/commits.sh": commits_sh,
            "overlays/a.nix": A_NIX,
            "overlays/b.nix": B_NIX,
            "README.txt": "fixture\n",
        },
        "chore(test): seed",
    )
    hub.issues[(REPO, 590)] = {
        "number": 590,
        "state": "open",
        "locked": False,
        "body": "",
        "title": "Wait for upstream",
    }
    w = World(tmp_path, hub, remote)
    w.upstream_merged()
    yield w
    await hub.stop()
    shutil.rmtree(tmp_path / "state", ignore_errors=True)
