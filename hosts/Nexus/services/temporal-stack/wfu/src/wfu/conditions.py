"""Condition checks (design §2.3): one upstream judgement per key, against
master's locked nixpkgs revisions. Only this module produces ``Evidence``."""

import asyncio
import os
import re
import tempfile
import threading
from datetime import UTC, datetime
from pathlib import Path
from urllib.parse import quote

import brotli
import ijson
from temporalio.exceptions import ApplicationError

from wfu import errors, github
from wfu.models import Condition, ConditionResult, Evidence, LockRevs, TagKey, Verdict
from wfu.versions import version_at_least

CHANNEL = "https://channels.nixos.org/nixos-unstable"
NIXPKGS = "nixos/nixpkgs"
_VERSION_RE = re.compile(r"[A-Za-z0-9._+-]{1,40}")
_SHA_RE = re.compile(r"[0-9a-f]{7,40}")
_BY_NAME_VERSION = re.compile(r'^\s*version\s*=\s*"([^"]+)";', re.M)
_download_lock = threading.Lock()


def _restricted(pattern: re.Pattern[str], value: object) -> str | None:
    return value if isinstance(value, str) and pattern.fullmatch(value) else None


def _not_found(what: str) -> ApplicationError:
    return ApplicationError(
        f"{what} not found upstream", type=errors.REF_NOT_FOUND, non_retryable=True
    )


class _Check:
    def __init__(self, key: TagKey, lock: LockRevs) -> None:
        self.key = key
        self.lock = lock
        self.now = datetime.now(UTC)

    def result(
        self, verdict: Verdict, reason: str | None = None, **fields: object
    ) -> ConditionResult:
        return ConditionResult(
            verdict,
            Evidence(self.key.condition, self.now, self.lock, **fields),
            reason,
        )


async def _upstream(path: str) -> github.Response:
    """A GitHub REST read of another repository: installation token first,
    anonymous when the token is refused or cannot see the repository (Open
    question 7's fallback)."""
    resp = await github.api("GET", path, github.READ)
    if resp.status in (403, 404):
        resp = await github.request("GET", github.API + path)
    return resp


async def _issue(owner: str, repo: str, n: str) -> dict:
    resp = await _upstream(f"/repos/{owner}/{repo}/issues/{n}")
    if resp.status in (404, 410):
        raise _not_found(f"{owner}/{repo}#{n}")
    return resp.check().json()


async def _pull(
    c: _Check, owner: str, repo: str, n: str
) -> tuple[dict | None, ConditionResult | None]:
    """The PR, or the verdict when the ref is not a merged PR."""
    issue = await _issue(owner, repo, n)
    if "pull_request" not in issue:
        return None, c.result(
            Verdict.NEEDS_HUMAN, "not_a_pull_request", upstream_state="issue"
        )
    resp = await _upstream(f"/repos/{owner}/{repo}/pulls/{n}")
    if resp.status == 404:
        raise _not_found(f"{owner}/{repo}#{n}")
    pr = resp.check().json()
    if pr.get("merged"):
        return pr, None
    if pr.get("state") == "closed":
        return None, c.result(
            Verdict.NEEDS_HUMAN, "closed_unmerged", upstream_state="closed"
        )
    return None, c.result(Verdict.PENDING, "open", upstream_state="open")


def _github_parts(ref: str) -> list[str] | None:
    parts = ref.split("/")
    return parts[1:] if parts[0] == "github.com" else None


async def _merged(c: _Check) -> ConditionResult:
    if gh := _github_parts(c.key.ref):
        if len(gh) != 3:
            return c.result(Verdict.NEEDS_HUMAN, "unsupported_ref")
        pr, verdict = await _pull(c, *gh)
        if verdict:
            return verdict
        return c.result(
            Verdict.MET,
            upstream_state="merged",
            merge_sha=_restricted(_SHA_RE, pr.get("merge_commit_sha")),
        )
    m = re.fullmatch(r"([^/]+)/(.+)/-/merge_requests/([0-9]+)", c.key.ref)
    if not m:
        return c.result(Verdict.NEEDS_HUMAN, "unsupported_ref")
    # The list endpoint: gitlab.gnome.org answers the single-MR one with 406.
    url = f"https://{m[1]}/api/v4/projects/{quote(m[2], safe='')}/merge_requests?iids%5B%5D={m[3]}"
    resp = await github.request("GET", url, accept="application/json")
    if resp.status == 404:
        raise _not_found(c.key.ref)
    mrs = resp.check().json()
    if not mrs:
        raise _not_found(c.key.ref)
    state = mrs[0].get("state")
    if state == "merged":
        return c.result(Verdict.MET, upstream_state="merged")
    if state == "closed":
        return c.result(Verdict.NEEDS_HUMAN, "closed_unmerged", upstream_state="closed")
    return c.result(Verdict.PENDING, "open", upstream_state="open")


_DISCUSSION = """query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) { discussion(number: $number) { closed stateReason } }
}"""


async def _discussion(c: _Check, owner: str, repo: str, n: str) -> ConditionResult:
    resp = await github.graphql(
        _DISCUSSION, {"owner": owner, "name": repo, "number": int(n)}, github.READ
    )
    if resp.status in (401, 403):
        return c.result(Verdict.NEEDS_HUMAN, "discussion_unreadable")
    data = resp.check().json()
    errs = data.get("errors") or []
    types = {e.get("type") for e in errs}
    if "NOT_FOUND" in types:
        raise _not_found(c.key.ref)
    if "FORBIDDEN" in types:
        return c.result(Verdict.NEEDS_HUMAN, "discussion_unreadable")
    if errs:
        # RATE_LIMITED, or a backend error answered as HTTP 200: retried.
        raise github.transient(
            "GraphQL error reading a discussion", github.retry_delay(resp.headers)
        )
    disc = ((data.get("data") or {}).get("repository") or {}).get("discussion")
    if disc is None:
        raise _not_found(c.key.ref)
    if not disc.get("closed"):
        return c.result(Verdict.PENDING, "open", upstream_state="open")
    if disc.get("stateReason") in ("DUPLICATE", "OUTDATED"):
        reason = disc["stateReason"].lower()
        return c.result(
            Verdict.NEEDS_HUMAN,
            reason,
            upstream_state="closed",
            state_reason=reason,
        )
    return c.result(Verdict.MET, upstream_state="closed")


async def _closed(c: _Check) -> ConditionResult:
    gh = _github_parts(c.key.ref)
    if gh and len(gh) == 4 and gh[2] == "discussions":
        return await _discussion(c, gh[0], gh[1], gh[3])
    if not gh or len(gh) != 3:
        return c.result(Verdict.NEEDS_HUMAN, "unsupported_ref")
    issue = await _issue(*gh)
    if issue.get("state") != "closed":
        return c.result(Verdict.PENDING, "open", upstream_state="open")
    reason = issue.get("state_reason")
    if reason in ("not_planned", "duplicate"):
        return c.result(
            Verdict.NEEDS_HUMAN, reason, upstream_state="closed", state_reason=reason
        )
    return c.result(
        Verdict.MET,
        upstream_state="closed",
        state_reason=_restricted(re.compile(r"[a-z_]{1,40}"), reason),
    )


async def _unstable(c: _Check) -> ConditionResult:
    gh = _github_parts(c.key.ref)
    if not gh or f"{gh[0]}/{gh[1]}" != NIXPKGS:
        return c.result(Verdict.NEEDS_HUMAN, "unsupported_ref")
    if len(gh) == 4 and gh[2] == "commit":
        sha = gh[3]
    elif len(gh) == 3:
        pr, verdict = await _pull(c, *gh)
        if verdict:
            return verdict
        sha = pr.get("merge_commit_sha") or ""
    else:
        return c.result(Verdict.NEEDS_HUMAN, "unsupported_ref")
    if not _SHA_RE.fullmatch(sha):
        return c.result(Verdict.NEEDS_HUMAN, "unsupported_ref")
    resp = await _upstream(
        f"/repos/NixOS/nixpkgs/compare/{sha}...{c.lock.nixpkgs}?per_page=1"
    )
    if resp.status == 404:
        raise _not_found(sha)
    status = resp.check().json().get("status")
    if status in ("ahead", "identical"):
        return c.result(Verdict.MET, upstream_state=status, merge_sha=sha)
    return c.result(
        Verdict.PENDING, "not_in_locked_nixpkgs", upstream_state="behind", merge_sha=sha
    )


async def _green(c: _Check) -> ConditionResult:
    m = re.fullmatch(r"([^/]+)/job/([^/]+)/([^/]+)/([^/]+)", c.key.ref)
    if not m:
        return c.result(Verdict.NEEDS_HUMAN, "unsupported_ref")
    url = f"https://{m[1]}/api/latestbuilds?nr=1&project={quote(m[2])}&jobset={quote(m[3])}&job={quote(m[4])}"
    resp = await github.request("GET", url, accept="application/json")
    if resp.status == 404:
        raise _not_found(c.key.ref)
    builds = resp.check().json()
    if not builds:
        return c.result(Verdict.PENDING, "no_build")
    status = builds[0].get("buildstatus")
    status = status if isinstance(status, int) else None
    if status == 0:
        return c.result(Verdict.MET, build_status=0)
    return c.result(Verdict.PENDING, "build_failed", build_status=status)


def _state_dir() -> Path:
    return Path(os.environ.get("WFU_STATE_DIR", "/var/lib/wfu"))


class _Reader:
    """Brotli-decompressing file-like whose ``read(n)`` returns at most n
    bytes, which ijson requires."""

    def __init__(self, raw) -> None:
        self.raw = raw
        self.dec = brotli.Decompressor()
        self.buf = b""

    def read(self, n: int = -1) -> bytes:
        while len(self.buf) < max(n, 1):
            chunk = self.raw.read(1 << 16)
            if not chunk:
                break
            self.buf += self.dec.process(chunk)
        out, self.buf = (self.buf, b"") if n < 0 else (self.buf[:n], self.buf[n:])
        return out


def _download(release_url: str) -> Path:
    """The release's packages.json.br in the cache, downloaded once per
    release; older releases' files are removed."""
    cache = _state_dir() / "packages"
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / f"{release_url.rstrip('/').rsplit('/', 1)[1]}.json.br"
    with _download_lock:
        if not path.exists():
            tmp: Path | None = None
            try:
                with (
                    github.open_stream(f"{release_url}/packages.json.br") as src,
                    tempfile.NamedTemporaryFile(
                        dir=cache, suffix=".tmp", delete=False
                    ) as dst,
                ):
                    tmp = Path(dst.name)
                    while chunk := src.read(1 << 20):
                        dst.write(chunk)
                tmp.rename(path)
            except BaseException:
                if tmp is not None:
                    tmp.unlink(missing_ok=True)
                raise
            # An open reader keeps a removed file's data.
            for old in cache.iterdir():
                if old != path:
                    old.unlink()
    return path


def _channel_version(release_url: str, attr: str) -> str | None:
    with open(_download(release_url), "rb") as f:
        for name, pkg in ijson.kvitems(_Reader(f), "packages"):
            if name == attr:
                return _restricted(_VERSION_RE, pkg.get("version"))
    return None


async def _master_version(c: _Check, attr: str) -> str | None:
    if not re.fullmatch(r"[A-Za-z0-9_+-]+", attr):
        return None
    path = f"/repos/NixOS/nixpkgs/contents/pkgs/by-name/{attr[:2].lower()}/{attr}/package.nix?ref={c.lock.nixpkgs_master}"
    resp = await _upstream_raw(path)
    if resp.status == 404:
        return None
    m = _BY_NAME_VERSION.search(resp.check().body.decode(errors="replace"))
    return _restricted(_VERSION_RE, m[1]) if m else None


async def _upstream_raw(path: str) -> github.Response:
    raw = "application/vnd.github.raw+json"
    resp = await github.api("GET", path, github.READ, accept=raw)
    if resp.status in (403, 404):
        resp = await github.request("GET", github.API + path, accept=raw)
    return resp


async def _version(c: _Check) -> ConditionResult:
    attr, wanted = c.key.ref.split(">=", 1)
    fields = {"version_wanted": _restricted(_VERSION_RE, wanted)}
    resp = (
        await github.request("GET", f"{CHANNEL}/git-revision", accept="text/plain")
    ).check()
    if resp.body.decode().strip() != c.lock.nixpkgs:
        # Open question 5: only the channel head's packages.json is used.
        return c.result(Verdict.PENDING, "lock_not_channel_head", **fields)
    release = resp.url.rsplit("/", 1)[0]
    locked = await asyncio.to_thread(_channel_version, release, attr)
    master = await _master_version(c, attr)
    fields |= {"version_locked": locked, "version_master": master}
    if locked is None or master is None:
        return c.result(Verdict.NEEDS_HUMAN, "unresolvable", **fields)
    if version_at_least(locked, wanted) and version_at_least(master, wanted):
        return c.result(Verdict.MET, **fields)
    return c.result(Verdict.PENDING, "version_lower", **fields)


_CHECKS = {
    Condition.MERGED: _merged,
    Condition.CLOSED: _closed,
    Condition.UNSTABLE: _unstable,
    Condition.GREEN: _green,
    Condition.VERSION: _version,
}


async def check(key: TagKey, lock: LockRevs) -> ConditionResult:
    """Judge ``key`` now. Raises RefNotFound on an upstream 404,
    GitHubTransient and GitHubAuthFailed as ``wfu.github``."""
    return await _CHECKS[key.condition](_Check(key, lock))
