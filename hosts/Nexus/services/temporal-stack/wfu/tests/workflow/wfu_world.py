"""A scripted World behind fake activities registered under the real names.

The World holds master (its SHA counter and the key's tag sites), the
upstream verdict, the key's bot branch, PR, attempt log and record, CI and
Claude scripts, and every side effect the fakes performed. By default each
fake derives its answer from that state the way the real activity would (a
push of an unchanged commit is a no-op, a push or PR with the condition not
met raises ConditionNotMet, …); ``script`` queues per-activity answers that
take precedence, one per call (a callable gets the World and the activity's
arguments, and may be async), and ``broken`` makes an activity fail every
call until cleared.
"""

import asyncio
import hashlib
import inspect
from collections import Counter, defaultdict
from collections.abc import Callable
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime, timedelta
from typing import Any

from temporalio import activity
from temporalio.client import WorkflowExecutionStatus
from temporalio.common import WorkflowIDConflictPolicy
from temporalio.converter import value_to_type
from temporalio.exceptions import ApplicationError

from wfu import api, errors, timing
from wfu.errors import SessionDetails
from wfu.models import (
    AttemptLog,
    BranchInfo,
    CiState,
    CiStatus,
    ClaudeEditRequest,
    ClaudeOutcome,
    ClaudeStatus,
    CommentRequest,
    Condition,
    ConditionResult,
    Evidence,
    LockRevs,
    PrInfo,
    PrState,
    PrStatus,
    PushRequest,
    PushResult,
    Record,
    RecordComment,
    RelayHeartbeat,
    ScannedTag,
    ScanResult,
    TagKey,
    TagSite,
    Verdict,
)

LOCK = LockRevs("a" * 40, "b" * 40)


def sha(n: int) -> str:
    return f"{n:040x}"


@dataclass(frozen=True)
class Fail:
    """A scripted failure: ``ApplicationError(type, details)``."""

    type: str
    details: Any = None
    non_retryable: bool = False
    next_retry_delay: timedelta | None = None

    def error(self) -> ApplicationError:
        """``details`` is one detail, or a tuple of them."""
        if self.details is None:
            details: tuple[Any, ...] = ()
        elif isinstance(self.details, tuple):
            details = self.details
        else:
            details = (self.details,)
        return ApplicationError(
            self.type,
            *details,
            type=self.type,
            non_retryable=self.non_retryable,
            next_retry_delay=self.next_retry_delay,
        )


def prior_sessions() -> int:
    """Sessions a retried claude_edit reported in its last heartbeat."""
    details = activity.info().heartbeat_details
    if not details:
        return 0
    return value_to_type(RelayHeartbeat, details[0]).sessions_started


def removed(world: "World", req: ClaudeEditRequest, sessions: int = 1) -> ClaudeOutcome:
    """A successful edit from where the relay would start: the remote bot
    head unless the request asks for a fresh base.

    Raises what the relay raises before reaching the runner: InvalidRequest
    for an attempt outside 1..MAX_ATTEMPTS or a ``base_sha`` that is not one
    of this World's master commits (where the key's site would be missing),
    PatchDoesNotApply when the branch is not above ``base_sha`` and no fresh
    base is asked for (``repo.prepare_bundle``).
    """
    known = {sha(n) for n in range(1, world.master + 1)}
    if not 1 <= req.attempt <= timing.MAX_ATTEMPTS or req.base_sha not in known:
        raise Fail(
            errors.INVALID_REQUEST, SessionDetails(prior_sessions()), non_retryable=True
        ).error()
    if (
        world.branch is not None
        and not req.fresh_base
        and world.branch.base_sha != req.base_sha
    ):
        raise Fail(errors.PATCH_DOES_NOT_APPLY, non_retryable=True).error()
    start = (
        world.branch.head_sha
        if world.branch is not None and not req.fresh_base
        else req.base_sha
    )
    return ClaudeOutcome(
        ClaudeStatus.REMOVED,
        start,
        f"-tag {req.job_id}\n",
        "fix(nexus): drop a satisfied wait",
        "removed",
        "",
        prior_sessions() + sessions,
    )


@dataclass
class World:
    key: TagKey
    master: int = 1
    sites: list[TagSite] | None = field(
        default_factory=lambda: [TagSite("hosts/BrightFalls/default.nix", 10)]
    )
    other_keys: list[TagKey] = field(default_factory=list)
    verdict: Verdict = Verdict.MET
    reason: str | None = None
    pr: PrInfo | None = None
    log: AttemptLog | None = None
    branch: BranchInfo | None = None
    record: RecordComment | None = None
    non_bot_commit: bool = False
    github_ok: bool = True
    hold_switch: bool = False
    """hold_before_edit's answer; claude_edit, push_branch and
    open_or_update_pr refuse while it is set, as the real ones do."""
    refused: Counter[str] = field(default_factory=Counter)
    """Calls refused by ``hold_switch``; not in ``calls``."""
    next_pr: int = 100
    script: dict[str, list[Any]] = field(default_factory=lambda: defaultdict(list))
    broken: dict[str, Fail] = field(default_factory=dict)
    hold: dict[str, asyncio.Event] = field(default_factory=dict)
    ci: Callable[["World", str], CiStatus] = lambda w, head: CiStatus(
        CiState.GREEN, run_id=1
    )
    cancelled: Counter[str] = field(default_factory=Counter)
    entered: Counter[str] = field(default_factory=Counter)
    """Calls of held activities, counted before they block."""
    calls: Counter[str] = field(default_factory=Counter)
    ref_updates: list[str] = field(default_factory=list)
    prs_opened: list[int] = field(default_factory=list)
    comments: dict[str, CommentRequest] = field(default_factory=dict)
    drafts: int = 0
    records: list[RecordComment] = field(default_factory=list)
    renders: int = 0
    claude_jobs: list[ClaudeEditRequest] = field(default_factory=list)
    pushes: list[PushRequest] = field(default_factory=list)
    started: list[TagKey] = field(default_factory=list)

    # User and upstream actions

    def merge(self) -> None:
        assert self.pr is not None
        self.pr = replace(self.pr, status=PrStatus.MERGED)

    def close(self) -> None:
        assert self.pr is not None
        self.pr = replace(self.pr, status=PrStatus.CLOSED)

    def reopen(self) -> None:
        assert self.pr is not None
        self.pr = replace(self.pr, status=PrStatus.OPEN)

    def ready(self) -> None:
        assert self.pr is not None
        self.pr = replace(self.pr, draft=False)

    def user_push(self) -> None:
        """A non-bot commit on the bot branch (a user push or "Update
        branch")."""
        self.non_bot_commit = True
        if self.branch is not None:
            self.branch = replace(self.branch, head_sha=sha(0xBEEF), bot_only=False)
        if self.pr is not None:
            self.pr = replace(self.pr, head_sha=sha(0xBEEF))

    def remove_tag(self) -> None:
        """The owner removes the key's tag: master moves without it."""
        self.sites = None
        self.master += 1

    def advance_master(self, commits: int = 1) -> None:
        self.master += commits

    def delete_branch(self) -> None:
        self.branch = None

    # Plumbing

    async def _held(self, name: str) -> None:
        """Block while ``hold[name]`` is set and unset; heartbeat meanwhile so
        cancellation (and a terminated workflow) reaches the activity."""
        event = self.hold.get(name)
        if event is None:
            return
        self.entered[name] += 1
        try:
            while not event.is_set():
                activity.heartbeat(RelayHeartbeat(1, 1, 0))
                await asyncio.sleep(0.2)
        except asyncio.CancelledError:
            self.cancelled[name] += 1
            raise

    def _refuse_if_held(self, name: str, *details: Any) -> None:
        if self.hold_switch:
            self.refused[name] += 1
            raise Fail(
                errors.HELD_BEFORE_EDIT, details or None, non_retryable=True
            ).error()

    def _scripted(self, name: str, *args: Any) -> tuple[bool, Any]:
        self.calls[name] += 1
        if name in self.broken:
            raise self.broken[name].error()
        if name not in (api.CLAUDE_EDIT, api.HOLD_BEFORE_EDIT) and not self.github_ok:
            raise ApplicationError("auth", type=errors.GITHUB_AUTH_FAILED)
        queue = self.script.get(name)
        if not queue:
            return False, None
        item = queue.pop(0)
        if isinstance(item, Fail):
            raise item.error()
        if callable(item):
            return True, item(self, *args)
        return True, item

    def push(self, req: PushRequest) -> PushResult:
        """push_branch as the real one behaves on this World."""
        commit = self.commit_for(req)
        if self.branch is not None and self.branch.head_sha == commit:
            return PushResult(commit)
        if (
            self.branch is None
            and self.pr is not None
            and self.pr.status != PrStatus.OPEN
        ):
            raise Fail(
                errors.PR_CLOSED,
                errors.PrClosedDetails(self.pr.status == PrStatus.MERGED),
            ).error()
        if self.sites is None:
            raise Fail(errors.KEY_GONE).error()
        if self.non_bot_commit:
            raise Fail(errors.LEASE_REJECTED).error()
        if self.verdict != Verdict.MET:
            raise Fail(errors.CONDITION_NOT_MET).error()
        self.branch = BranchInfo(self.key.branch, commit, req.base_sha, True)
        self.ref_updates.append(commit)
        if self.pr is not None:
            self.pr = replace(self.pr, head_sha=commit)
        return PushResult(commit)

    def open_pr(self, draft: bool, log: AttemptLog) -> PrInfo:
        """open_or_update_pr as the real one behaves on this World: creating
        the PR re-checks the condition, updating an existing PR's marker does
        not."""
        if self.pr is None and self.verdict != Verdict.MET:
            raise Fail(errors.CONDITION_NOT_MET).error()
        assert self.branch is not None
        # Core keeps the marker's earlier entries, replacing one of the same
        # attempt and job.
        earlier = [] if self.log is None else self.log.entries
        added = {(e.attempt, e.job_id) for e in log.entries}
        kept = [e for e in earlier if (e.attempt, e.job_id) not in added]
        self.log = replace(log, entries=kept + log.entries)
        if self.pr is None:
            self.pr = PrInfo(self.next_pr, PrStatus.OPEN, draft, self.branch.head_sha)
            self.prs_opened.append(self.next_pr)
            self.next_pr += 1
        else:
            self.pr = replace(
                self.pr, draft=self.pr.draft or draft, head_sha=self.branch.head_sha
            )
        return self.pr

    def scan(self) -> ScanResult:
        """scan_master as the real one would see this World's master."""
        tags = [ScannedTag(k, [TagSite("a.nix", 1)]) for k in self.other_keys]
        if self.sites is not None:
            tags.append(ScannedTag(self.key, self.sites))
        return ScanResult(sha(self.master), LOCK, tags)

    def commit_for(self, req: PushRequest) -> str:
        material = f"{req.job_id}|{req.start_sha}|{req.diff}|{req.message}|{req.commit_ts.isoformat()}"
        return hashlib.sha1(material.encode()).hexdigest()

    def activities(self) -> list[Callable[..., Any]]:
        """Fakes for every activity, registered under the real names."""
        w = self

        @activity.defn(name=api.SCAN_MASTER)
        async def scan_master() -> ScanResult:
            await w._held(api.SCAN_MASTER)
            hit, value = w._scripted(api.SCAN_MASTER)
            return value if hit else w.scan()

        @activity.defn(name=api.CHECK_CONDITION)
        async def check_condition(key: TagKey) -> ConditionResult:
            hit, value = w._scripted(api.CHECK_CONDITION, key)
            if hit:
                return value
            evidence = Evidence(key.condition, datetime.now(UTC), LOCK)
            return ConditionResult(w.verdict, evidence, w.reason)

        @activity.defn(name=api.ENSURE_WAIT_WORKFLOWS)
        async def ensure_wait_workflows(keys: list[TagKey]) -> int:
            hit, value = w._scripted(api.ENSURE_WAIT_WORKFLOWS, keys)
            if hit:
                return value
            client = activity.client()
            started = 0
            for key in keys:
                try:
                    desc = await client.get_workflow_handle(key.workflow_id).describe()
                    if desc.status == WorkflowExecutionStatus.RUNNING:
                        continue
                except Exception:
                    pass
                await client.start_workflow(
                    api.WAIT_FOR_UPSTREAM,
                    args=[key, None],
                    id=key.workflow_id,
                    task_queue=api.TASK_QUEUE,
                    id_conflict_policy=WorkflowIDConflictPolicy.USE_EXISTING,
                )
                w.started.append(key)
                started += 1
            return started

        @activity.defn(name=api.FIND_RECORD_FOR_KEY)
        async def find_record_for_key(key: TagKey) -> Record:
            await w._held(api.FIND_RECORD_FOR_KEY)
            hit, value = w._scripted(api.FIND_RECORD_FOR_KEY, key)
            if hit:
                return value
            return Record(w.pr, w.log, w.branch, w.record)

        @activity.defn(name=api.PROBE_GITHUB)
        async def probe_github() -> None:
            w._scripted(api.PROBE_GITHUB)

        @activity.defn(name=api.CLAUDE_EDIT)
        async def claude_edit(req: ClaudeEditRequest) -> ClaudeOutcome:
            w._refuse_if_held(api.CLAUDE_EDIT, SessionDetails(prior_sessions()))
            w.claude_jobs.append(req)
            await w._held(api.CLAUDE_EDIT)
            hit, value = w._scripted(api.CLAUDE_EDIT, req)
            if inspect.isawaitable(value):
                value = await value
            return value if hit else removed(w, req)

        @activity.defn(name=api.PUSH_BRANCH)
        async def push_branch(req: PushRequest) -> PushResult:
            w._refuse_if_held(api.PUSH_BRANCH)
            w.pushes.append(req)
            await w._held(api.PUSH_BRANCH)
            hit, value = w._scripted(api.PUSH_BRANCH, req)
            if inspect.isawaitable(value):
                value = await value
            return value if hit else w.push(req)

        @activity.defn(name=api.OPEN_OR_UPDATE_PR)
        async def open_or_update_pr(
            key: TagKey, draft: bool, log: AttemptLog
        ) -> PrInfo:
            w._refuse_if_held(api.OPEN_OR_UPDATE_PR)
            hit, value = w._scripted(api.OPEN_OR_UPDATE_PR, key, draft, log)
            return value if hit else w.open_pr(draft, log)

        @activity.defn(name=api.CI_STATUS)
        async def ci_status(key: TagKey, head: str) -> CiStatus:
            hit, value = w._scripted(api.CI_STATUS, key, head)
            return value if hit else w.ci(w, head)

        @activity.defn(name=api.PR_STATE)
        async def pr_state(key: TagKey) -> PrState:
            hit, value = w._scripted(api.PR_STATE, key)
            return value if hit else PrState(w.pr, w.non_bot_commit)

        @activity.defn(name=api.COMMENT)
        async def comment(req: CommentRequest) -> None:
            w._scripted(api.COMMENT, req)
            w.comments.setdefault(req.notice_id, req)

        @activity.defn(name=api.CONVERT_TO_DRAFT)
        async def convert_to_draft(key: TagKey) -> None:
            w._scripted(api.CONVERT_TO_DRAFT, key)
            assert w.pr is not None
            if not w.pr.draft:
                w.drafts += 1
                w.pr = replace(w.pr, draft=True)

        @activity.defn(name=api.WRITE_RECORD)
        async def write_record(record: RecordComment) -> None:
            w._scripted(api.WRITE_RECORD, record)
            w.record = record
            w.records.append(record)

        @activity.defn(name=api.RENDER_TRACKING_ISSUE)
        async def render_tracking_issue() -> None:
            w._scripted(api.RENDER_TRACKING_ISSUE)
            w.renders += 1

        @activity.defn(name=api.HOLD_BEFORE_EDIT)
        async def hold_before_edit() -> bool:
            hit, value = w._scripted(api.HOLD_BEFORE_EDIT)
            return value if hit else w.hold_switch

        return [
            scan_master,
            check_condition,
            ensure_wait_workflows,
            find_record_for_key,
            probe_github,
            claude_edit,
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


def cond(verdict: Verdict, reason: str | None = None) -> Any:
    """A scripted check_condition answer."""

    def answer(w: World, k: TagKey) -> ConditionResult:
        return ConditionResult(
            verdict, Evidence(k.condition, datetime.now(UTC), LOCK), reason
        )

    return answer


def run_of(head: str) -> int:
    """A run ID per head, so that a new push gets a new run."""
    return int(head[:6], 16)


def red(behind_by: int | None = None) -> Callable[[World, str], CiStatus]:
    return lambda w, head: CiStatus(
        CiState.RED, run_id=run_of(head), behind_by=behind_by
    )


def ci(state: CiState) -> Callable[[World, str], CiStatus]:
    return lambda w, head: CiStatus(state, run_id=run_of(head))


def red_first(behind_by: int | None = None):
    """CI red on the first pushed head, green on every later one."""
    first: list[str] = []

    def status(w, head):
        first[:] = first or [head]
        if head == first[0]:
            return CiStatus(CiState.RED, run_id=run_of(head), behind_by=behind_by)
        return CiStatus(CiState.GREEN, run_id=run_of(head))

    return status


_serial = Counter[str]()


def new_key(condition: Condition = Condition.MERGED, label: str = "k") -> TagKey:
    """A key no other test in the process uses (one workflow ID each)."""
    _serial[label] += 1
    return TagKey(condition, f"NixOS/nixpkgs#{label}{_serial[label]}")
