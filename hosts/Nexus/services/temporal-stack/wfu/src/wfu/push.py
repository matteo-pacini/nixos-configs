"""The push path (design §5.1): build the deterministic commit ``C`` from a
Claude patch, compare with the remote, validate, gate, lint and push
``refs/heads/wait-for/*`` only."""

import re
import tempfile
from pathlib import Path

from temporalio import activity
from temporalio.exceptions import ApplicationError

from wfu import errors, evidence, gate, github, records, render, repo, tags, timing
from wfu.errors import LintDetails, PolicyDetails, PrClosedDetails
from wfu.models import (
    ConditionResult,
    CiFacts,
    LintFact,
    LockRevs,
    PrStatus,
    PushRequest,
    PushResult,
    TagKey,
    Verdict,
)

_SHA = re.compile(r"[0-9a-f]{40}")
MAX_MESSAGE = 8000
COMMITS_SH = ".github/scripts/lint/commits.sh"
_DONE = object()

BAD_SUBJECT = "subject is not type(scope): summary"
FOREIGN_CLOSE = "closing keyword before a foreign ref"
COMMITS_FAILED = "failed"
PARSE_ERROR = "parse error"
NOT_FORMATTED = "not formatted"
MESSAGE_CLOSES = "closing keyword before a ref in the commit message"
MESSAGE_MENTION = "mention in the commit message"
MESSAGE_UPSTREAM_REF = "upstream ref outside backticks in the commit message"
LINT_MESSAGES = tags.LINT_MESSAGES + (
    MESSAGE_CLOSES,
    MESSAGE_MENTION,
    MESSAGE_UPSTREAM_REF,
    BAD_SUBJECT,
    FOREIGN_CLOSE,
    COMMITS_FAILED,
    PARSE_ERROR,
    NOT_FORMATTED,
)
"""Every ``LintFact.message`` core produces (here and in ``wfu.cifacts``):
fixed templates, so a fact whose message is not one of these is not ours."""
LINT_TOOLS = ("repo-lint", "commits.sh", "nixfmt", "tag-grammar")
"""Every ``LintFact.tool`` core produces."""
# Stricter than commits.sh, which allows closing our own issues: the bot
# closes nothing, and mentions nobody.
_CLOSES = re.compile(
    r"(?<![A-Za-z0-9_])(close[sd]?|fix(e[sd])?|resolve[sd]?):?\s+"
    r"(#\d+|[\w.-]+/[\w.-]+#\d+|https?://github\.com/[\w.-]+/[\w.-]+/(issues|pull)/\d+)",
    re.I,
)
_MENTION = re.compile(r"@\w")
# A ref outside backticks makes GitHub cross-reference every bot push from
# the upstream issue or PR.
_UPSTREAM_REF = re.compile(
    r"[\w.-]+/[\w.-]+#\d+|github\.com/[\w.-]+/[\w.-]+/(issues|pull)/\d+"
)
_CODE_SPAN = re.compile(r"`[^`]*`")

# GitHub starts no workflow for a head commit carrying one of these, so the
# bot PR would wait for a CI run that never comes.
_SKIP_CI = re.compile(
    r"\[(skip ci|ci skip|no ci|skip actions|actions skip)\]|^skip-checks:\s*true\s*$",
    re.I | re.M,
)


def _beat() -> None:
    if activity.in_activity():
        activity.heartbeat()


def _policy(rule: str, msg: str) -> ApplicationError:
    return ApplicationError(
        msg, PolicyDetails([rule], []), type=errors.POLICY_VIOLATION, non_retryable=True
    )


def _validate(req: PushRequest) -> None:
    if not req.key.branch.startswith("wait-for/"):
        raise _policy("branch", "not a wait-for branch")
    for sha in (req.base_sha, req.start_sha, req.expected_remote):
        if sha is not None and not _SHA.fullmatch(sha):
            raise repo.patch_error("malformed SHA")
    m = req.message
    if (
        not m.strip()
        or len(m) > MAX_MESSAGE
        or re.search(r"[\x00-\x08\x0b-\x1f\x7f]", m)
        or render.BIDI.search(m)
        or _SKIP_CI.search(m)
        or not m.split("\n", 1)[0].strip()
    ):
        raise _policy("message", "commit message rejected")
    facts = []
    if _CLOSES.search(m):
        facts.append(LintFact("commits.sh", MESSAGE_CLOSES))
    if _MENTION.search(m):
        facts.append(LintFact("commits.sh", MESSAGE_MENTION))
    if _UPSTREAM_REF.search(_CODE_SPAN.sub("", m)):
        facts.append(LintFact("commits.sh", MESSAGE_UPSTREAM_REF))
    if facts:
        raise ApplicationError(
            "commit message lints failed",
            LintDetails(CiFacts(lint=facts)),
            type=errors.LOCAL_LINT_FAILED,
            non_retryable=True,
        )


async def build_commit(req: PushRequest) -> str:
    """``C``: the patch applied to ``start_sha`` in a scratch index, committed
    by the bot at ``commit_ts``. Equal requests give equal SHAs."""
    with tempfile.TemporaryDirectory() as tmp:
        env = {"GIT_INDEX_FILE": str(Path(tmp) / "index")}
        await repo.git("read-tree", req.start_sha, env=env)
        if req.diff.strip():
            try:
                await repo.git(
                    "apply",
                    "--cached",
                    "--whitespace=nowarn",
                    "-",
                    input=req.diff.encode(),
                    env=env,
                )
            except repo.GitError:
                raise repo.patch_error(
                    "the patch does not apply to start_sha"
                ) from None
        tree = (await repo.git("write-tree", env=env)).decode().strip()
    ts = f"@{int(req.commit_ts.timestamp())} +0000"
    who = {"NAME": github.bot_login(), "EMAIL": github.bot_email(), "DATE": ts}
    env = {
        f"GIT_{role}_{k}": v for role in ("AUTHOR", "COMMITTER") for k, v in who.items()
    }
    message = req.message.rstrip("\n") + "\n"
    return (
        (
            await repo.git(
                "commit-tree",
                tree,
                "-p",
                req.start_sha,
                "-F",
                "-",
                input=message.encode(),
                env=env,
            )
        )
        .decode()
        .strip()
    )


async def _compare(req: PushRequest, c: str, remote: str | None) -> object:
    """Step 3: ``_DONE`` when the remote already is ``C``, else the lease's
    expected value ("" for a new branch)."""
    if remote == c:
        return _DONE
    if remote is None:
        if req.start_sha != req.base_sha:
            raise repo.patch_error("new branch must start at base")
        return ""
    info = await repo.branch_info(req.key)
    if info is None:
        # A stale branch already on master: replaced like an absent one.
        if req.start_sha != req.base_sha:
            raise repo.patch_error("a replaced branch must start at base")
        return remote
    if not info.bot_only:
        raise repo.lease_error("branch has a commit not by the bot")
    if req.start_sha == remote and await repo.is_ancestor(req.base_sha, remote):
        return remote
    if req.start_sha == req.base_sha and req.expected_remote == remote:
        return remote
    raise repo.patch_error(
        "start_sha matches neither the remote head nor a regeneration"
    )


async def _commits_sh(master: str, base: str, c: str, body: str) -> list[LintFact]:
    script = await repo.show(master, COMMITS_SH)
    if script is None:
        return []
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "commits.sh"
        path.write_bytes(script)
        code, out = await repo.run(
            "bash",
            str(path),
            base,
            c,
            github.repo(),
            cwd=repo.path(),
            env={"PR_BODY": body},
        )
    if code == 0:
        return []
    facts = []
    for line in out.decode(errors="replace").splitlines():
        if "subject is not" in line:
            facts.append(LintFact("commits.sh", BAD_SUBJECT))
        elif "closing keyword" in line:
            where = "PR body" if line.startswith("PR body") else None
            facts.append(LintFact("commits.sh", FOREIGN_CLOSE, where))
    return facts or [LintFact("commits.sh", COMMITS_FAILED)]


async def _nixfmt(c: str, path: str) -> LintFact | None:
    blob = await repo.git("cat-file", "blob", f"{c}:{path}")
    code, out = await repo.run(
        "nixfmt", "--check", "-", cwd=repo.path(), env={}, input=blob
    )
    if code == 0:
        return None
    if m := re.search(r"<stdin>:(\d+):(\d+):", out.decode(errors="replace")):
        return LintFact("nixfmt", PARSE_ERROR, f"{path}:{m[1]}:{m[2]}")
    return LintFact("nixfmt", NOT_FORMATTED, path)


async def lints(
    master: str, base: str, c: str, body: str, changes: list[gate.FileChange]
) -> list[LintFact]:
    """Step 7: master's commits.sh with the repo and ``PR_BODY``,
    ``nixfmt --check`` and the tag grammar on every changed blob."""
    facts = await _commits_sh(master, base, c, body)
    for ch in changes:
        if ch.status == "D":
            continue
        if ch.path.endswith(".nix") and (fact := await _nixfmt(c, ch.path)):
            facts.append(fact)
        for finding in tags.lint(ch.path, enumerate(ch.new, 1)):
            loc, _, problem = finding.rpartition(": ")
            facts.append(LintFact("tag-grammar", problem, loc))
    return facts


async def _first_parent_of_master(base: str, master: str) -> bool:
    chain = await repo.git(
        "rev-list",
        "--first-parent",
        f"--max-count={timing.BASE_MAX_BEHIND + 1}",
        master,
    )
    return base in chain.decode().split()


async def _raise_if_pr_closed(key: TagKey) -> None:
    if pr := await records.latest_pr(key, github.PUSH):
        info = records.pr_info(pr)
        if info.status != PrStatus.OPEN:
            raise ApplicationError(
                "the key's PR is closed",
                PrClosedDetails(info.status == PrStatus.MERGED),
                type=errors.PR_CLOSED,
                non_retryable=True,
            )


async def _condition(key: TagKey, lock: LockRevs) -> ConditionResult:
    result = await evidence.get(key, lock, timing.EVIDENCE_REUSE_MAX_AGE)
    if result.verdict != Verdict.MET:
        raise ApplicationError(
            "condition no longer met",
            type=errors.CONDITION_NOT_MET,
            non_retryable=True,
        )
    return result


async def _body_and_lints(
    req: PushRequest,
    master: str,
    c: str,
    result: ConditionResult,
    changes: list[gate.FileChange],
) -> tuple[str, list[LintFact]]:
    sites = await repo.sites(req.key, req.base_sha)
    body = render.pr_body(req.key, sites, result, req.message)
    return body, await lints(master, req.base_sha, c, body, changes)


async def push(req: PushRequest) -> PushResult:
    """Design §5.1, steps 1-9 in order. Raises PrClosed, KeyGone,
    PatchDoesNotApply, LeaseRejected, ConditionNotMet, PolicyViolation,
    LocalLintFailed (recorded in the result instead when ``final``, except
    a closing keyword or a mention in the commit message, which is never
    pushed), GitHubTransient and GitHubAuthFailed.

    A ``final`` push found already done (a lost completion) reports its lint
    facts again.
    """
    _validate(req)
    key: TagKey = req.key
    async with repo.locked():
        master = await repo.fetch(github.PUSH)
        _beat()
        remote = await repo.remote_head(key)
        if remote is None:
            await _raise_if_pr_closed(key)
        for sha in (req.base_sha, req.start_sha):
            if not await repo.exists(sha):
                raise repo.patch_error("unknown base or start SHA")
        # By path: a site whose line merely moved on master is still there.
        on_master = {s.path for s in await repo.sites(key, master)}
        on_base = {s.path for s in await repo.sites(key, req.base_sha)}
        if not on_master or not on_base <= on_master:
            raise ApplicationError(
                "a site of the key is gone from master",
                type=errors.KEY_GONE,
                non_retryable=True,
            )

        c = await build_commit(req)
        lease = await _compare(req, c, remote)
        if lease is not _DONE:
            await repo.validate_base(req.base_sha, master)
            # A stale branch (already on master) is replaced like an absent
            # one, so its replacement is a new branch too.
            new_branch = remote is None or await repo.branch_info(key) is None
            if new_branch and not await _first_parent_of_master(req.base_sha, master):
                raise repo.patch_error("a new branch's base must be a master tip")
        lock = await repo.lock_revs(master)
    if lease is _DONE and not req.final:
        return PushResult(c)

    # Outside the lock: a version refresh can take minutes, and other
    # activities need the clone meanwhile. The lease still guards the push.
    result = await _condition(key, lock)
    _beat()

    async with repo.locked():
        if lease is _DONE:
            changes = await gate.changes(req.base_sha, c)
            _, facts = await _body_and_lints(req, master, c, result, changes)
            return PushResult(c, CiFacts(lint=facts) if facts else None)

        changes = await gate.check(key, req.base_sha, c)
        body, facts = await _body_and_lints(req, master, c, result, changes)
        _beat()

        if gate.tripwire(req.message) or gate.tripwire(body):
            raise ApplicationError(
                "tripwire",
                PolicyDetails(["tripwire"], []),
                type=errors.POLICY_VIOLATION,
                non_retryable=True,
            )
        if facts and not req.final:
            raise ApplicationError(
                "local lints failed",
                LintDetails(CiFacts(lint=facts)),
                type=errors.LOCAL_LINT_FAILED,
                non_retryable=True,
            )

        ref = f"refs/heads/{key.branch}"
        try:
            await repo.network(
                "push",
                "-q",
                "--porcelain",
                f"--force-with-lease={ref}:{lease}",
                "origin",
                f"{c}:{ref}",
                permissions=github.PUSH,
            )
        except repo.GitError:
            await repo.fetch(github.PUSH)
            now = await repo.remote_head(key)
            if now == remote:
                raise ApplicationError(
                    "git push failed", type=errors.GITHUB_TRANSIENT
                ) from None
            if now is None:
                await _raise_if_pr_closed(key)
            if await _compare(req, c, now) is _DONE:
                return PushResult(c, CiFacts(lint=facts) if facts else None)
            raise repo.lease_error("the remote moved during the push") from None
        await repo.git("update-ref", f"refs/remotes/origin/{key.branch}", c)
    return PushResult(c, CiFacts(lint=facts) if facts else None)
