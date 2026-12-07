"""Values exchanged by activities and workflows, and the carried workflow state.

Plain dataclasses for temporalio's default JSON converter: fields are JSON
primitives, lists, str-valued enums, datetimes (ISO strings on the wire) or
other dataclasses here. Methods and properties are not serialised. Every
datetime is timezone-aware UTC.
"""

import hashlib
import re
from dataclasses import dataclass, field
from datetime import datetime
from enum import StrEnum


class Condition(StrEnum):
    """A tag condition that gets a workflow (manual tags and WATCH get none)."""

    UNSTABLE = "unstable"
    MERGED = "merged"
    CLOSED = "closed"
    GREEN = "green"
    VERSION = "version"


@dataclass(frozen=True)
class TagKey:
    """Identity of one wait: a condition and its ref.

    ``ref`` is the canonical form produced by ``wfu.tags``; two tags with the
    same condition and canonical ref are one key, wherever they sit.
    """

    condition: Condition
    ref: str

    @property
    def key(self) -> str:
        """``"<condition> <ref>"``, the string every hash is taken over."""
        return f"{self.condition} {self.ref}"

    @property
    def h16(self) -> str:
        """First 16 hex digits of the SHA-256 of ``key``."""
        return hashlib.sha256(self.key.encode()).hexdigest()[:16]

    @property
    def h8(self) -> str:
        return self.h16[:8]

    @property
    def workflow_id(self) -> str:
        """``wfu-<h16>``."""
        return f"wfu-{self.h16}"

    @property
    def branch(self) -> str:
        """``wait-for/<readable>-<h8>``.

        readable is ``key`` lower-cased, every run of characters outside
        ``[a-z0-9]`` turned into one ``-``, cut to 40 characters, with no
        leading or trailing ``-``.
        """
        readable = re.sub(r"[^a-z0-9]+", "-", self.key.lower()).strip("-")
        return f"wait-for/{readable[:40].strip('-')}-{self.h8}"


@dataclass(frozen=True)
class TagSite:
    """Where a key's tag sits on master: repo-relative path, 1-based line."""

    path: str
    line: int


@dataclass(frozen=True)
class LockRevs:
    """``locked.rev`` of the root inputs ``nixpkgs`` and ``nixpkgs-master`` in
    master's flake.lock."""

    nixpkgs: str
    nixpkgs_master: str


@dataclass(frozen=True)
class ScannedTag:
    key: TagKey
    sites: list[TagSite]


@dataclass(frozen=True)
class ScanResult:
    """An accepted scan of master (``SuspiciousScan`` is raised instead of
    returning a suspicious one)."""

    master_sha: str
    lock: LockRevs
    tags: list[ScannedTag]

    def sites_of(self, key: TagKey) -> list[TagSite] | None:
        """The key's sites, or None when the key is absent from this scan."""
        for tag in self.tags:
            if tag.key == key:
                return tag.sites
        return None


class Verdict(StrEnum):
    MET = "met"
    PENDING = "pending"
    NEEDS_HUMAN = "needs_human"


@dataclass(frozen=True)
class Evidence:
    """What a check saw. Only the check code produces it (design §2.3).

    String fields that may reach a prompt are restricted: versions and attrs
    to ``[A-Za-z0-9._+-]{1,40}``, SHAs to ``[0-9a-f]{7,40}``, states and
    reasons to ``[a-z_]{1,40}``. Fields a condition does not use are None.
    """

    condition: Condition
    checked_at: datetime
    lock: LockRevs
    upstream_state: str | None = None
    state_reason: str | None = None
    merge_sha: str | None = None
    build_status: int | None = None
    version_wanted: str | None = None
    version_locked: str | None = None
    version_master: str | None = None


@dataclass(frozen=True)
class ConditionResult:
    """``reason`` explains a NEEDS_HUMAN or PENDING verdict, in
    ``[a-z_]{1,40}`` (e.g. ``closed_unmerged``, ``not_planned``,
    ``unresolvable``); None when met."""

    verdict: Verdict
    evidence: Evidence
    reason: str | None = None


class PrStatus(StrEnum):
    OPEN = "open"
    CLOSED = "closed"
    MERGED = "merged"


@dataclass(frozen=True)
class PrInfo:
    """The key's bot PR (head ref == ``TagKey.branch``)."""

    number: int
    status: PrStatus
    draft: bool
    head_sha: str


@dataclass(frozen=True)
class PrState:
    """``pr`` is None when the key has no PR. ``non_bot_commit`` is true when
    the PR head has a commit above the base not authored by the bot (a user
    push or "Update branch"). ``mergeable`` is GitHub's value, None while
    unknown."""

    pr: PrInfo | None
    non_bot_commit: bool = False
    mergeable: bool | None = None


@dataclass(frozen=True)
class BranchInfo:
    """A remote ``wait-for/*`` branch. ``base_sha`` is the first master
    commit on its first-parent chain; ``bot_only`` is true when every commit
    above it is bot-authored."""

    name: str
    head_sha: str
    base_sha: str
    bot_only: bool


class ParkReason(StrEnum):
    """Why a workflow parked; written to the record and the PR marker.
    ADOPTED_DRAFT: PREPARE found an open draft bot PR whose record and marker
    give no park reason. HELD_BEFORE_EDIT: the hold switch keeps the key in
    HELD; it is not a NEEDS_HUMAN park."""

    CONDITION_NEEDS_HUMAN = "condition_needs_human"
    REF_NOT_FOUND = "ref_not_found"
    CHECK_FAILED = "check_failed"
    DENIED_PATH = "denied_path"
    CANNOT_REMOVE = "cannot_remove"
    POLICY_VIOLATION = "policy_violation"
    PATCH_DOES_NOT_APPLY = "patch_does_not_apply"
    ATTEMPTS_EXHAUSTED = "attempts_exhausted"
    SESSIONS_EXHAUSTED = "sessions_exhausted"
    CONDITION_FLAPPED = "condition_flapped"
    CI_NO_RUN = "ci_no_run"
    CI_CEILING = "ci_ceiling"
    CI_ABNORMAL = "ci_abnormal"
    KEY_GONE_PR_OPEN = "key_gone_pr_open"
    SIDE_EFFECT_FAILED = "side_effect_failed"
    TRACKING_ISSUE_UNAVAILABLE = "tracking_issue_unavailable"
    GITHUB_AUTH = "github_auth"
    CLAUDE_AUTH = "claude_auth"
    ADOPTED_DRAFT = "adopted_draft"
    HELD_BEFORE_EDIT = "held_before_edit"


class Phase(StrEnum):
    """Workflow phases (design §3.2). DONE, GONE and CANCELLED end the run;
    every other phase loops."""

    WAITING = "waiting"
    PREPARE = "prepare"
    EDIT = "edit"
    PUSH = "push"
    FINAL = "final"
    WAIT_CI = "wait_ci"
    AWAIT_REVIEW = "await_review"
    NEEDS_HUMAN = "needs_human"
    HUMAN_TOOK_OVER = "human_took_over"
    REJECTED = "rejected"
    AUTH_PARKED_GITHUB = "auth_parked_github"
    AUTH_PARKED_CLAUDE = "auth_parked_claude"
    HELD = "held"
    DONE = "done"
    GONE = "gone"
    CANCELLED = "cancelled"


@dataclass(frozen=True)
class AttemptEntry:
    """One counted attempt. ``result`` is ``[a-z_]{1,40}`` (e.g. ``pushed``,
    ``no_change``, ``lint_failed``, ``ci_red``). ``notes`` is rendered for the
    reviewer: the workflow composes it from the attempt's summary and risk
    notes (as sanitised by the relay) and truncates it to 1000 characters."""

    attempt: int
    job_id: str
    result: str
    head_sha: str | None = None
    notes: str = ""


@dataclass(frozen=True)
class AttemptLog:
    """The attempt log in the bot marker comment of a PR; authoritative for
    attempts when a PR is adopted."""

    attempts: int
    sessions_used: int
    base_sha: str
    wait_ci_started_at: datetime | None = None
    await_review_started_at: datetime | None = None
    park_reason: ParkReason | None = None
    entries: list[AttemptEntry] = field(default_factory=list)


class RecordNote(StrEnum):
    DRAFT_FAILED = "draft_failed"
    CANCELLED = "cancelled"
    FINAL_PUSHED = "final_pushed"
    """FINAL pushed its patch to the branch, but opening the PR failed with
    ConditionNotMet."""


@dataclass(frozen=True)
class RecordComment:
    """The key's bot record comment on the tracking issue."""

    key: TagKey
    phase: Phase
    attempts_counted: int
    sessions_used: int
    park_reason: ParkReason | None = None
    last_pushable_job_id: str | None = None
    note: RecordNote | None = None


@dataclass(frozen=True)
class Record:
    """Everything bot-authored GitHub holds for a key; content from other
    authors is never read into it."""

    pr: PrInfo | None = None
    log: AttemptLog | None = None
    branch: BranchInfo | None = None
    record: RecordComment | None = None


class CiState(StrEnum):
    """Classification of the latest pr-build run on a head (the highest
    ``run_number``).

    GREEN: completed/success, every job success or skipped. RED: failure or
    timed_out. INFRA: a failure the classifier attributes to infrastructure.
    ABNORMAL: action_required, startup_failure, neutral or stale.
    NO_RUN: no run on the head yet; CONFLICT: no run and ``mergeable`` is
    False. PENDING: queued or in progress, or the head is not the PR's.
    """

    PENDING = "pending"
    NO_RUN = "no_run"
    CONFLICT = "conflict"
    GREEN = "green"
    RED = "red"
    CANCELLED = "cancelled"
    INFRA = "infra"
    ABNORMAL = "abnormal"


@dataclass(frozen=True)
class CiStatus:
    """``behind_by`` is how many commits master is ahead of the branch's
    base_sha (None when unknown); WAIT_CI compares it with
    ``timing.FRESH_BASE_AFTER``."""

    state: CiState
    run_id: int | None = None
    run_attempt: int | None = None
    conclusion: str | None = None
    mergeable: bool | None = None
    behind_by: int | None = None


class CiErrorClass(StrEnum):
    EVAL = "eval"
    BUILD = "build"
    LINT = "lint"
    TEST = "test"
    TIMEOUT = "timeout"
    INFRA = "infra"
    UNKNOWN = "unknown"


@dataclass(frozen=True)
class CiFailure:
    """One failed step. ``location`` is a repo ``path:line:col``; ``names``
    holds only identifiers that occur in our diff. No free text."""

    job: str
    step: str
    error_class: CiErrorClass
    exit_code: int | None = None
    location: str | None = None
    names: list[str] = field(default_factory=list)


@dataclass(frozen=True)
class LintFact:
    """``tool`` is one of ``repo-lint``, ``commits.sh``, ``nixfmt``,
    ``tag-grammar``; ``message`` is that tool's own message, filtered."""

    tool: str
    message: str
    location: str | None = None


@dataclass(frozen=True)
class CiFacts:
    """Structured failure facts for Claude (design §4.4). ``degraded`` is true
    when logs were unavailable and the facts are partial."""

    failures: list[CiFailure] = field(default_factory=list)
    lint: list[LintFact] = field(default_factory=list)
    degraded: bool = False


@dataclass(frozen=True)
class ClaudeEditRequest:
    """Input of ``claude_edit``; the activity re-validates every field.

    Claude starts from the remote bot head when the branch exists and
    ``fresh_base`` is false, else from ``base_sha``. ``ci_run`` names a red
    pr-build run whose facts the activity fetches itself; ``lint_facts`` come
    from a ``LocalLintFailed`` and are re-filtered by the activity.
    """

    key: TagKey
    attempt: int
    job_id: str
    base_sha: str
    fresh_base: bool = False
    ci_run: int | None = None
    lint_facts: CiFacts | None = None


class ClaudeStatus(StrEnum):
    REMOVED = "removed"
    CANNOT_REMOVE = "cannot_remove"


@dataclass(frozen=True)
class ClaudeOutcome:
    """A finished session's result. ``diff`` applies to ``start_sha``.
    ``sessions_started`` counts every session started for this job_id across
    activity retries, except a session whose first response was a usage-limit
    rejection."""

    status: ClaudeStatus
    start_sha: str
    diff: str
    message: str
    summary: str
    risk_notes: str
    sessions_started: int


@dataclass(frozen=True)
class RelayHeartbeat:
    """Heartbeat details of ``claude_edit``, read back on its retries.
    ``runs`` counts attempts that reached the runner, ``busy`` the
    ``RunnerBusy`` refusals."""

    sessions_started: int = 0
    runs: int = 0
    busy: int = 0


@dataclass(frozen=True)
class PushRequest:
    """Input of ``push_branch`` (design §5.1). ``expected_remote`` is the
    remote head the workflow last saw (None: no branch); a regeneration
    passes ``start_sha == base_sha`` with ``expected_remote`` set. Equal
    requests build the same commit. ``notes`` is the ``AttemptEntry.notes`` of
    the attempt that produced the patch, for the entry written at PUSH or
    FINAL; push_branch ignores it."""

    key: TagKey
    attempt: int
    job_id: str
    base_sha: str
    start_sha: str
    diff: str
    message: str
    commit_ts: datetime
    expected_remote: str | None
    final: bool = False
    notes: str = ""


@dataclass(frozen=True)
class PushResult:
    """``lint_facts`` is set only by a ``final`` push whose lints failed (they
    are recorded instead of raised)."""

    head: str
    lint_facts: CiFacts | None = None


class CommentKind(StrEnum):
    """Python-rendered notices. Each goes on the key's PR when one is open,
    else on the key's record comment."""

    PARKED = "parked"
    INFRA_RERUN = "infra_rerun"
    KEY_GONE = "key_gone"
    CLAUDE_AUTH = "claude_auth"


@dataclass(frozen=True)
class CommentRequest:
    """``notice_id`` makes the comment idempotent: a repeat with the same id
    changes nothing."""

    key: TagKey
    kind: CommentKind
    notice_id: str
    park_reason: ParkReason | None = None
    facts: CiFacts | None = None


@dataclass(frozen=True)
class LastPushable:
    """The newest patch that passed the gate but not the lints (design §3.2).
    Cleared on every successful push. ``notes`` is the ``AttemptEntry.notes``
    of the attempt that produced it."""

    job_id: str
    start_sha: str
    diff: str
    message: str
    notes: str = ""


@dataclass
class WfuState:
    """State carried by ``WaitForUpstream`` across continue-as-new; also the
    ``state`` query's result. A cache: activities re-derive and re-validate
    what they rely on.

    ``attempt`` counts attempts (≤ ``timing.MAX_ATTEMPTS``). The ``*_at``
    fields are the deadlines' start points, never reset by continue-as-new,
    adoption or AUTH_PARKED. ``pending_push`` is the push to resume after
    AUTH_PARKED(github), with its original job_id and commit_ts.
    ``auth_return_phase`` is set only in the AUTH_PARKED phases.
    ``held_from`` is the phase HELD was entered from; read only in HELD.
    ``record_written`` is true once the current park's write_record
    succeeded; only then may a missing record be taken as deleted by the
    owner. ``draft_pending`` is true while the current park's
    convert_to_draft has not succeeded: the parked loop retries it, and a PR
    that is still ready is not the owner's ready flip. ``pending_notice`` is
    a park's or AUTH_PARKED(claude)'s comment that GitHub auth failure kept
    from being posted; the parked loop posts it once auth works.
    ``pending_record`` is the park's (or HELD's) record exactly as built when
    it parked (or was held), kept until write_record succeeds; the parked
    loop (or HELD's) retries that record unchanged.
    ``gone_seen_on`` is the master SHA of the last scan the key was absent
    from (None once present again). ``fresh_base`` asks the next EDIT to start
    from ``base_sha`` rather than the remote bot head. ``lint_facts`` feed the
    next EDIT after a ``LocalLintFailed``. ``watch_only`` marks AWAIT_REVIEW
    entered from a parked phase, where only the user's decision is awaited.
    """

    key: TagKey
    phase: Phase = Phase.WAITING
    attempt: int = 0
    pr: int | None = None
    base_sha: str | None = None
    last_pushed_sha: str | None = None
    ci_run: int | None = None
    sessions_used: int = 0
    park_reason: ParkReason | None = None
    last_pushable: LastPushable | None = None
    pending_push: PushRequest | None = None
    fresh_base: bool = False
    lint_facts: CiFacts | None = None
    watch_only: bool = False
    wait_ci_started_at: datetime | None = None
    ci_poll_step: int = 0
    infra_notice_sent: bool = False
    await_review_started_at: datetime | None = None
    condition_checked_at: datetime | None = None
    auth_return_phase: Phase | None = None
    held_from: Phase | None = None
    pending_reset_at: datetime | None = None
    gone_seen_on: str | None = None
    gone_notice_sent: bool = False
    read_backoff_step: int = 0
    record_written: bool = False
    draft_pending: bool = False
    pending_notice: CommentRequest | None = None
    pending_record: RecordComment | None = None
