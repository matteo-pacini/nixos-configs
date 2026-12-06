"""The worker's own clean clone of the repository and every git call made
on it (design §5).

The clone lives at ``$WFU_STATE_DIR/repo`` and is fetched from
``$WFU_GIT_URL`` (default ``https://github.com/$WFU_REPO.git``). Git runs
with hooks, fsmonitor, system and global config off. The installation token
reaches git only as an ``http.<origin>.extraheader`` entry in the
subprocess environment (``GIT_CONFIG_COUNT``), never in argv, the
process environment or a file. Operations that use the clone hold ``LOCK``,
taken with ``locked()``.
"""

import asyncio
import base64
import contextlib
import json
import os
import re
import signal
import tempfile
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from pathlib import Path
from urllib.parse import urlsplit

from temporalio import activity

from temporalio.exceptions import ApplicationError

from wfu import errors, evidence, github, render, tags, timing
from wfu.models import BranchInfo, LockRevs, TagKey, TagSite, Verdict

LOCK = asyncio.Lock()
MASTER = "refs/remotes/origin/master"
LOW_SPEED_LIMIT = 1000
LOW_SPEED_TIME = 60
"""A transfer slower than LOW_SPEED_LIMIT bytes/s for LOW_SPEED_TIME seconds
is abandoned: a stalled remote must not outlive the activity's timeouts."""
_AUTH_REFUSED = re.compile(
    rb"Authentication failed|could not read Username|returned error: 40[13]"
)


@asynccontextmanager
async def locked() -> AsyncIterator[None]:
    """Hold ``LOCK``, heartbeating while waiting for it when inside an
    activity: the holder may keep it for minutes."""
    while True:
        try:
            await asyncio.wait_for(LOCK.acquire(), timeout=evidence.HEARTBEAT_EVERY)
            break
        except TimeoutError:
            if activity.in_activity():
                activity.heartbeat()
    try:
        yield
    finally:
        LOCK.release()


class GitError(Exception):
    def __init__(self, args: tuple[str, ...], code: int, stderr: bytes) -> None:
        super().__init__(f"git {args[0]} exited {code}")
        self.code = code
        self.stderr = stderr


def path() -> Path:
    return Path(os.environ.get("WFU_STATE_DIR", "/var/lib/wfu")) / "repo"


def remote_url() -> str:
    return os.environ.get("WFU_GIT_URL", f"https://github.com/{github.repo()}.git")


def _env(token: str | None, extra: dict[str, str] | None) -> dict[str, str]:
    config = [
        ("core.hooksPath", "/dev/null"),
        ("core.fsmonitor", "false"),
        ("core.symlinks", "false"),
        ("http.lowSpeedLimit", str(LOW_SPEED_LIMIT)),
        ("http.lowSpeedTime", str(LOW_SPEED_TIME)),
    ]
    if token:
        cred = base64.b64encode(f"x-access-token:{token}".encode()).decode()
        u = urlsplit(remote_url())
        config.append(
            (
                f"http.{u.scheme}://{u.netloc}/.extraheader",
                f"AUTHORIZATION: basic {cred}",
            )
        )
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith(("GIT_", "CREDENTIALS_DIRECTORY", "GITHUB_"))
    }
    env |= {
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_CONFIG_COUNT": str(len(config)),
    }
    for i, (k, v) in enumerate(config):
        env[f"GIT_CONFIG_KEY_{i}"] = k
        env[f"GIT_CONFIG_VALUE_{i}"] = v
    return env | (extra or {})


async def _spawn(
    argv: tuple[str, ...],
    cwd: Path,
    env: dict[str, str],
    input: bytes | None,
    stderr: int,
) -> tuple[int, bytes, bytes]:
    """Run ``argv`` in its own process group; (exit code, stdout, stderr).
    The group is killed if the caller is cancelled or fails before the
    process exits, so no git or helper outlives its activity."""
    proc = await asyncio.create_subprocess_exec(
        *argv,
        cwd=cwd,
        env=env,
        stdin=asyncio.subprocess.PIPE
        if input is not None
        else asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=stderr,
        start_new_session=True,
    )
    try:
        out, err = await proc.communicate(input)
    finally:
        if proc.returncode is None:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            await proc.wait()
    return proc.returncode or 0, out, err or b""


async def git(
    *args: str,
    input: bytes | None = None,
    token: str | None = None,
    env: dict[str, str] | None = None,
    cwd: Path | None = None,
    check: bool = True,
) -> bytes:
    """Run git in the clone; stdout. Raises GitError on a non-zero exit when
    ``check``."""
    code, out, err = await _spawn(
        ("git", *args), cwd or path(), _env(token, env), input, asyncio.subprocess.PIPE
    )
    if check and code:
        raise GitError(args, code, err)
    return out


async def run(
    *argv: str, cwd: Path, env: dict[str, str], input: bytes | None = None
) -> tuple[int, bytes]:
    """Run a non-git tool with the clone's git environment; (exit code,
    stdout + stderr)."""
    code, out, _ = await _spawn(
        argv, cwd, _env(None, env), input, asyncio.subprocess.STDOUT
    )
    return code, out


async def network(*args: str, permissions: dict[str, str]) -> bytes:
    """A git call that talks to the remote, with an installation token.

    On failure the cached tokens are dropped, so a retry mints afresh; a
    refusal by the server is GitHubAuthFailed, anything else GitError.
    """
    try:
        return await git(*args, token=await github.token(permissions))
    except GitError as e:
        github.forget_tokens()
        if _AUTH_REFUSED.search(e.stderr):
            raise github.auth_failed(f"git {args[0]}: credentials refused") from None
        raise


async def fetch(permissions: dict[str, str] = github.READ) -> str:
    """Create the clone if needed and fetch master and every ``wait-for/*``
    branch (pruned); returns master's SHA. Caller holds LOCK."""
    if not (path() / ".git").exists():
        path().mkdir(parents=True, exist_ok=True)
        await git("init", "-q", "-b", "wfu-unused")
    await git("config", "remote.origin.url", remote_url())
    await network(
        "fetch",
        "-q",
        "--prune",
        "--no-tags",
        "origin",
        f"+refs/heads/master:{MASTER}",
        "+refs/heads/wait-for/*:refs/remotes/origin/wait-for/*",
        permissions=permissions,
    )
    return await rev_parse(MASTER)


async def rev_parse(rev: str) -> str:
    return (
        (await git("rev-parse", "--verify", "-q", f"{rev}^{{commit}}")).decode().strip()
    )


async def remote_head(key: TagKey) -> str | None:
    out = await git(
        "rev-parse", "--verify", "-q", f"refs/remotes/origin/{key.branch}", check=False
    )
    return out.decode().strip() or None


async def is_ancestor(a: str, b: str) -> bool:
    return not (await git_status("merge-base", "--is-ancestor", a, b))


async def git_status(*args: str) -> int:
    """Exit code of a git call in the clone."""
    try:
        await git(*args)
        return 0
    except GitError as e:
        return e.code


async def count(a: str, b: str) -> int:
    """Commits in ``a..b``."""
    return int(await git("rev-list", "--count", f"{a}..{b}"))


async def exists(sha: str) -> bool:
    return not await git_status("cat-file", "-e", f"{sha}^{{commit}}")


async def show(rev: str, file: str) -> bytes | None:
    if await git_status("cat-file", "-e", f"{rev}:{file}"):
        return None
    return await git("cat-file", "blob", f"{rev}:{file}")


async def grep_tags(rev: str) -> list[tags.GrepHit]:
    """Every tag-like line at ``rev``. Raises GitError when git grep fails
    (exit > 1; exit 1 only means no match)."""
    args = ("grep", "-nIE", tags.GREP_PATTERN, rev, "--", *tags.GREP_EXCLUDES)
    code, out, err = await _spawn(
        ("git", *args), path(), _env(None, None), None, asyncio.subprocess.PIPE
    )
    if code > 1:
        raise GitError(args, code, err)
    return tags.parse_grep(out.decode(errors="replace"), rev)


async def sites(key: TagKey, rev: str) -> list[TagSite]:
    for t in tags.scan(await grep_tags(rev)):
        if t.key == key:
            return t.sites
    return []


async def lock_revs(rev: str) -> LockRevs:
    lock = json.loads(await git("cat-file", "blob", f"{rev}:flake.lock"))
    nodes = lock["nodes"]
    root = nodes[lock.get("root", "root")]["inputs"]
    return LockRevs(
        nodes[root["nixpkgs"]]["locked"]["rev"],
        nodes[root["nixpkgs-master"]]["locked"]["rev"],
    )


async def bot_only(base: str, head: str) -> bool:
    """Every commit in ``base..head`` is authored and committed by the bot."""
    out = await git("log", "--format=%ae %ce", f"{base}..{head}")
    email = github.bot_email()
    return all(line == f"{email} {email}" for line in out.decode().splitlines())


async def branch_info(key: TagKey) -> BranchInfo | None:
    """The key's remote branch as last fetched; None when there is none or
    its head is already on master (a stale branch, which a new attempt
    replaces). A branch with no history in common with master has its root
    commit as ``base_sha`` and is not ``bot_only``. Caller holds LOCK."""
    head = await remote_head(key)
    if head is None:
        return None
    above = (
        (await git("rev-list", "--first-parent", head, "--not", MASTER))
        .decode()
        .split()
    )
    if not above:
        return None
    if not await exists(f"{above[-1]}^1"):
        # A root commit: the branch shares no history with master, so it
        # has no base and is not the bot's.
        return BranchInfo(key.branch, head, above[-1], False)
    base = await rev_parse(f"{above[-1]}^1")
    return BranchInfo(key.branch, head, base, await bot_only(base, head))


def patch_error(msg: str) -> ApplicationError:
    return ApplicationError(msg, type=errors.PATCH_DOES_NOT_APPLY, non_retryable=True)


def lease_error(msg: str) -> ApplicationError:
    return ApplicationError(msg, type=errors.LEASE_REJECTED, non_retryable=True)


async def validate_base(base_sha: str, master: str) -> None:
    """``base_sha`` is an ancestor of master at most
    ``timing.BASE_MAX_BEHIND`` commits behind; PatchDoesNotApply if not."""
    if not await exists(base_sha) or not await is_ancestor(base_sha, master):
        raise patch_error("base is not on master")
    if await count(base_sha, master) > timing.BASE_MAX_BEHIND:
        raise patch_error("base is too far behind master")


async def prepare_bundle(
    key: TagKey, base_sha: str, fresh_base: bool
) -> tuple[str, bytes]:
    """``(start_sha, bundle)`` for a Claude job.

    ``start_sha`` is the remote bot head when the key's branch exists, is
    not stale (already on master) and ``fresh_base`` is false, else
    ``base_sha``. The bundle holds master and
    the key's branch (``refs/remotes/origin/...``), so both SHAs. Raises
    PatchDoesNotApply when ``base_sha`` is not on master within
    ``BASE_MAX_BEHIND`` or the branch is not above it, LeaseRejected when the
    branch has a commit not by the bot.
    """
    async with locked():
        master = await fetch()
        await validate_base(base_sha, master)
        head = await remote_head(key)
        refs = [MASTER]
        start = base_sha
        if head is not None:
            refs.append(f"refs/remotes/origin/{key.branch}")
            info = await branch_info(key)
            if info and not info.bot_only:
                raise lease_error("branch has a commit not by the bot")
            if info and not fresh_base:
                if not await is_ancestor(base_sha, head):
                    raise patch_error("branch is not above base")
                if not await bot_only(base_sha, head):
                    raise lease_error("branch has a commit not by the bot")
                start = head
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "b.bundle"
            await git("bundle", "create", "-q", str(out), *refs)
            return start, out.read_bytes()


async def prompt_context(key: TagKey, start_sha: str) -> tuple[list[TagSite], str]:
    """The key's sites and the evidence sentence from the evidence cache
    (refreshed when older than ``timing.EVIDENCE_REUSE_MAX_AGE``), restricted
    strings only.

    The sites are those at the base of the key's branch when ``start_sha``
    is its remote head (a later attempt, whose start has none left), else
    those at ``start_sha``. Raises ConditionNotMet when the condition no
    longer holds, so no session starts on a flapped condition.
    """
    async with locked():
        master = await fetch()
        if not await exists(start_sha):
            raise patch_error("start_sha unknown")
        at = start_sha
        if await remote_head(key) == start_sha and (info := await branch_info(key)):
            at = info.base_sha
        key_sites = await sites(key, at)
        lock = await lock_revs(master)
    result = await evidence.get(key, lock, timing.EVIDENCE_REUSE_MAX_AGE)
    if result.verdict != Verdict.MET:
        raise ApplicationError(
            "condition no longer met", type=errors.CONDITION_NOT_MET, non_retryable=True
        )
    return key_sites, render.evidence_sentence(key, result)
