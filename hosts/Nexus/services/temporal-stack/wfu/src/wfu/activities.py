"""Every activity except ``claude_edit`` (design §3.3), registered under the
names and signatures fixed in ``wfu.api``. ``ACTIVITIES`` lists them for the
worker."""

import asyncio
import json
import os
from pathlib import Path

from temporalio import activity
from temporalio.client import WorkflowExecutionStatus
from temporalio.common import (
    SearchAttributePair,
    TypedSearchAttributes,
    WorkflowIDConflictPolicy,
    WorkflowIDReusePolicy,
)
from temporalio.exceptions import ApplicationError
from temporalio.service import RPCError, RPCStatusCode

from wfu import (
    api,
    cifacts,
    errors,
    evidence,
    gate,
    github,
    hold,
    push,
    records,
    render,
    repo,
    tags,
    timing,
)
from wfu.errors import PrClosedDetails
from wfu.models import (
    AttemptLog,
    CiState,
    CiStatus,
    CommentKind,
    CommentRequest,
    ConditionResult,
    Phase,
    PrInfo,
    PrState,
    PrStatus,
    PushRequest,
    PushResult,
    Record,
    RecordComment,
    ScanResult,
    TagKey,
    Verdict,
)

_DRAFT = """mutation($id: ID!) {
  convertPullRequestToDraft(input: {pullRequestId: $id}) { pullRequest { isDraft } }
}"""


def _scan_state() -> Path:
    return Path(os.environ.get("WFU_STATE_DIR", "/var/lib/wfu")) / "scan.json"


def _accept_scan(sha: str, keys: list[str]) -> None:
    """Design §2.1's sanity rule; raises SuspiciousScan (retryable)."""
    path = _scan_state()
    try:
        state = json.loads(path.read_text())
    except (OSError, ValueError):
        state = {}
    accepted, suspect = state.get("accepted"), state.get("suspect")
    gone = set(accepted["keys"]) - set(keys) if accepted else set()
    if not keys or len(gone) > timing.SCAN_MAX_DISAPPEARED:
        if not (suspect and suspect["keys"] == keys and suspect["sha"] != sha):
            if not suspect or suspect["keys"] != keys:
                _write(path, state | {"suspect": {"sha": sha, "keys": keys}})
            raise ApplicationError(
                f"suspicious scan: {len(keys)} keys, {len(gone)} gone",
                type=errors.SUSPICIOUS_SCAN,
            )
    _write(path, {"accepted": {"sha": sha, "keys": keys}})


def _write(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data))
    tmp.rename(path)


@activity.defn(name=api.SCAN_MASTER)
async def scan_master() -> ScanResult:
    async with repo.locked():
        sha = await repo.fetch()
        hits = await repo.grep_tags(sha)
        lock = await repo.lock_revs(sha)
    scanned = tags.scan(hits)
    _accept_scan(sha, [t.key.key for t in scanned])
    return ScanResult(sha, lock, scanned)


@activity.defn(name=api.CHECK_CONDITION)
async def check_condition(key: TagKey) -> ConditionResult:
    return await evidence.heartbeating(_check_condition(key))


async def _check_condition(key: TagKey) -> ConditionResult:
    async with repo.locked():
        lock = await repo.lock_revs(await repo.fetch())
    # WAITING polls up to POLL_JITTER early; a full EVIDENCE_REFRESH_MIN
    # would answer those polls from the cache and double the real interval.
    return await evidence.get(
        key, lock, timing.EVIDENCE_REFRESH_MIN - timing.POLL_JITTER
    )


@activity.defn(name=api.ENSURE_WAIT_WORKFLOWS)
async def ensure_wait_workflows(keys: list[TagKey]) -> int:
    client = activity.client()
    started = 0
    for key in keys:
        try:
            try:
                desc = await client.get_workflow_handle(key.workflow_id).describe()
                if desc.status == WorkflowExecutionStatus.RUNNING:
                    continue
            except RPCError as e:
                if e.status != RPCStatusCode.NOT_FOUND:
                    raise
            await client.start_workflow(
                api.WAIT_FOR_UPSTREAM,
                args=[key, None],
                id=key.workflow_id,
                task_queue=api.TASK_QUEUE,
                id_reuse_policy=WorkflowIDReusePolicy.ALLOW_DUPLICATE,
                id_conflict_policy=WorkflowIDConflictPolicy.USE_EXISTING,
                search_attributes=TypedSearchAttributes(
                    [
                        SearchAttributePair(api.SA_KEY, key.key),
                        SearchAttributePair(api.SA_STATE, Phase.WAITING.value),
                    ]
                ),
            )
            started += 1
        except Exception:
            activity.logger.exception(
                "starting the workflow of %s failed", key.workflow_id
            )
    return started


@activity.defn(name=api.FIND_RECORD_FOR_KEY)
async def find_record_for_key(key: TagKey) -> Record:
    pr = await records.latest_pr(key)
    log = None
    if pr:
        found = await records.pr_log(key, pr["number"])
        log = found[1] if found else None
    async with repo.locked():
        await repo.fetch()
        branch = await repo.branch_info(key)
    found_record = await records.record_comment(key)
    return Record(
        pr=records.pr_info(pr) if pr else None,
        log=log,
        branch=branch,
        record=found_record[1] if found_record else None,
    )


@activity.defn(name=api.PROBE_GITHUB)
async def probe_github() -> None:
    github.forget_tokens()
    # The full set: a missing permission must keep the key auth-parked.
    await github.token(github.ALL)


@activity.defn(name=api.PUSH_BRANCH)
async def push_branch(req: PushRequest) -> PushResult:
    hold.refuse_if_held()
    return await evidence.heartbeating(push.push(req))


def _pr_closed(info: PrInfo) -> ApplicationError:
    return ApplicationError(
        "the key's PR is closed",
        PrClosedDetails(info.status == PrStatus.MERGED),
        type=errors.PR_CLOSED,
        non_retryable=True,
    )


async def _draft(node_id: str) -> None:
    resp = (await github.graphql(_DRAFT, {"id": node_id}, github.PULLS)).check()
    if resp.json().get("errors"):
        raise ApplicationError("convertPullRequestToDraft failed", type="HttpError")


@activity.defn(name=api.OPEN_OR_UPDATE_PR)
async def open_or_update_pr(key: TagKey, draft: bool, log: AttemptLog) -> PrInfo:
    hold.refuse_if_held()
    return await evidence.heartbeating(_open_or_update_pr(key, draft, log))


async def _open_or_update_pr(key: TagKey, draft: bool, log: AttemptLog) -> PrInfo:
    pr = await records.latest_pr(key)
    if pr and records.pr_info(pr).status == PrStatus.OPEN:
        # A marker update: push_branch judged this head already, and the
        # PR's body and draft state stay as they are. The reviewer is
        # requested only if the PR has no marker yet (an earlier call
        # failed between creating the PR and writing the marker).
        async with records.key_lock(key):
            await _write_marker(key, pr["number"], log, request_review=True)
        return records.pr_info(pr)
    if pr is not None:
        raise _pr_closed(records.pr_info(pr))
    async with repo.locked():
        master = await repo.fetch()
        branch = await repo.branch_info(key)
        if branch is None:
            raise repo.patch_error("the key has no branch")
        if not branch.bot_only:
            raise repo.lease_error("branch has a commit not by the bot")
        # Commit e-mails are not authenticated: a branch that only looks
        # bot-made must pass the gate before it becomes a PR.
        await gate.check(key, branch.base_sha, branch.head_sha)
        lock = await repo.lock_revs(master)
        sites = await repo.sites(key, branch.base_sha)
        message = (await repo.git("log", "-1", "--format=%B", branch.head_sha)).decode()
    result = await evidence.get(key, lock, timing.EVIDENCE_REUSE_MAX_AGE)
    if result.verdict != Verdict.MET:
        raise ApplicationError(
            "condition no longer met", type=errors.CONDITION_NOT_MET, non_retryable=True
        )
    body = render.pr_body(key, sites, result, message)
    async with records.key_lock(key):
        pr = await records.latest_pr(key)
        if pr and records.pr_info(pr).status != PrStatus.OPEN:
            raise _pr_closed(records.pr_info(pr))
        if pr is None:
            resp = await github.api(
                "POST",
                f"/repos/{github.repo()}/pulls",
                github.PULLS,
                {
                    "title": render.pr_title(key),
                    "head": key.branch,
                    "base": "master",
                    "body": body,
                    "draft": draft,
                },
            )
            if resp.status == 422:
                pr = await records.latest_pr(key)
                if pr is None:
                    resp.check()
            else:
                pr = resp.check().json()
        assert pr is not None
        await _write_marker(key, pr["number"], log, request_review=True)
    return records.pr_info(pr)


async def _write_marker(
    key: TagKey, number: int, log: AttemptLog, request_review: bool
) -> None:
    """Create or update the PR's marker comment, its entries merged by
    attempt. With ``request_review``, a PR still without a marker also gets
    its reviewer requested first. Caller holds the key lock."""
    existing = await records.pr_log(key, number)
    if existing is not None:
        log = records.merge_log(existing[1], log)
    marker = render.log_comment(key, log)
    if existing is None:
        if request_review:
            reviewer = os.environ.get("WFU_REVIEWER", github.owner())
            resp = await github.api(
                "POST",
                f"/repos/{github.repo()}/pulls/{number}/requested_reviewers",
                github.PULLS,
                {"reviewers": [reviewer]},
            )
            if resp.status != 422:
                resp.check()
        (
            await github.api(
                "POST",
                f"/repos/{github.repo()}/issues/{number}/comments",
                github.PULLS,
                {"body": marker},
            )
        ).check()
    elif render.parse_log(key, marker) != existing[1]:
        (
            await github.api(
                "PATCH",
                f"/repos/{github.repo()}/issues/comments/{existing[0]}",
                github.PULLS,
                {"body": marker},
            )
        ).check()


@activity.defn(name=api.CI_STATUS)
async def ci_status(key: TagKey, head: str) -> CiStatus:
    pr = await records.latest_pr(key, github.CI)
    if pr is None or pr["state"] != "open" or pr["head"]["sha"] != head:
        return CiStatus(CiState.PENDING)
    full = (
        (
            await github.api(
                "GET", f"/repos/{github.repo()}/pulls/{pr['number']}", github.CI
            )
        )
        .check()
        .json()
    )
    mergeable = full.get("mergeable")
    async with repo.locked():
        master = await repo.fetch()
        branch = await repo.branch_info(key)
        behind = await repo.count(branch.base_sha, master) if branch else None
    runs = (
        (
            await github.api(
                "GET",
                f"/repos/{github.repo()}/actions/workflows/pr-build.yml/runs?head_sha={head}&event=pull_request&per_page=100",
                github.CI,
            )
        )
        .check()
        .json()["workflow_runs"]
    )
    runs = [r for r in runs if cifacts.is_ours(r, key) and r.get("head_sha") == head]
    if not runs:
        return CiStatus(
            CiState.CONFLICT if mergeable is False else CiState.NO_RUN,
            mergeable=mergeable,
            behind_by=behind,
        )
    run = max(runs, key=lambda r: r["run_number"])

    def status(state: CiState) -> CiStatus:
        return CiStatus(
            state,
            run["id"],
            run.get("run_attempt"),
            run.get("conclusion"),
            mergeable,
            behind,
        )

    if run.get("status") != "completed":
        return status(CiState.PENDING)
    conclusion = run.get("conclusion")
    if conclusion in ("success", "failure"):
        jobs = (
            (
                await github.api(
                    "GET",
                    f"/repos/{github.repo()}/actions/runs/{run['id']}/jobs?filter=latest&per_page=100",
                    github.CI,
                )
            )
            .check()
            .json()["jobs"]
        )
        if conclusion == "success":
            ok = all(j.get("conclusion") in ("success", "skipped") for j in jobs)
            return status(CiState.GREEN if ok else CiState.ABNORMAL)
        failed = [j for j in jobs if j.get("conclusion") in cifacts.FAILED]
        return status(
            CiState.INFRA
            if failed and all(map(cifacts.is_infra_job, failed))
            else CiState.RED
        )
    if conclusion == "timed_out":
        return status(CiState.RED)
    if conclusion == "cancelled":
        return status(CiState.CANCELLED)
    return status(CiState.ABNORMAL)


@activity.defn(name=api.PR_STATE)
async def pr_state(key: TagKey) -> PrState:
    pr = await records.latest_pr(key)
    if pr is None:
        return PrState(None)
    n = pr["number"]
    full = (
        (
            await github.api(
                "GET", f"/repos/{github.repo()}/pulls/{n}", github.PULLS_READ
            )
        )
        .check()
        .json()
    )
    commits = await github.paginate(
        f"/repos/{github.repo()}/pulls/{n}/commits", github.PULLS_READ
    )
    email = github.bot_email()
    non_bot = any(
        c["commit"]["author"]["email"] != email
        or c["commit"]["committer"]["email"] != email
        for c in commits
    )
    return PrState(records.pr_info(full), non_bot, full.get("mergeable"))


RECORD_NOTICES = (CommentKind.CLAUDE_AUTH,)
"""Notice kinds that go to the key's record comment when the key has no open
PR. The others are about a PR and are dropped without one."""


@activity.defn(name=api.COMMENT)
async def comment(req: CommentRequest) -> None:
    pr = await records.latest_pr(req.key)
    if pr and pr["state"] == "open":
        marker = render.notice_marker(req.key, req.notice_id)
        if any(
            marker in c["body"]
            for c in await records.bot_comments(pr["number"], github.PULLS_READ)
        ):
            return
        body = render.notice_comment(
            req.key,
            req.kind,
            req.notice_id,
            req.park_reason,
            cifacts.sanitize(req.facts) if req.facts else None,
        )
        (
            await github.api(
                "POST",
                f"/repos/{github.repo()}/issues/{pr['number']}/comments",
                github.PULLS,
                {"body": body},
            )
        ).check()
        return
    if req.kind not in RECORD_NOTICES:
        return
    await _require_known(req.key)
    await records.put_record(
        req.key,
        notice={
            "id": req.notice_id,
            "kind": req.kind.value,
            "park_reason": req.park_reason,
        },
    )


@activity.defn(name=api.CONVERT_TO_DRAFT)
async def convert_to_draft(key: TagKey) -> None:
    pr = await records.latest_pr(key)
    if pr and pr["state"] == "open" and not pr.get("draft"):
        await _draft(pr["node_id"])


async def _require_known(key: TagKey) -> None:
    """Raise KeyGone (non-retryable) for a key that master, the bot's PRs and
    the bot's records have never heard of: Temporal is unauthenticated, so
    a request alone does not make a key real."""
    async with repo.locked():
        if await repo.sites(key, await repo.fetch()):
            return
    if await records.latest_pr(key) or await records.record_comment(key):
        return
    raise ApplicationError(
        "the key is unknown to master and GitHub",
        type=errors.KEY_GONE,
        non_retryable=True,
    )


@activity.defn(name=api.WRITE_RECORD)
async def write_record(record: RecordComment) -> None:
    await _require_known(record.key)
    await records.put_record(record.key, record=record)
    try:
        async with asyncio.timeout(timing.RECORD_RENDER_TIMEOUT.total_seconds()):
            await records.render_tracking_issue()
    except Exception:
        # Reconcile renders again; a retry here would rewrite the record.
        activity.logger.exception("refreshing the tracking issue table failed")


@activity.defn(name=api.RENDER_TRACKING_ISSUE)
async def render_tracking_issue() -> None:
    await records.render_tracking_issue()


@activity.defn(name=api.HOLD_BEFORE_EDIT)
async def hold_before_edit() -> bool:
    return hold.held()


ACTIVITIES = [
    scan_master,
    check_condition,
    ensure_wait_workflows,
    find_record_for_key,
    probe_github,
    push_branch,
    open_or_update_pr,
    ci_status,
    pr_state,
    comment,
    convert_to_draft,
    write_record,
    render_tracking_issue,
    hold_before_edit,
]
"""Every activity on queue ``wfu``."""
