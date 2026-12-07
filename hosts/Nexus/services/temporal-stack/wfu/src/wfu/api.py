"""Names, signatures and options shared by workflows, activities and fakes.

The ``@activity.defn`` stubs below fix each activity's name and signature.
Workflows call them (``workflow.execute_activity(api.pr_state, key,
**api.activity_options(api.PR_STATE))``); real implementations and test
fakes register their own functions under the same names with the same
signatures. Every input is re-validated by the implementation.
"""

from datetime import timedelta
from typing import Any

from temporalio import activity
from temporalio.common import RetryPolicy, SearchAttributeKey

from wfu import errors, timing
from wfu.models import (
    AttemptLog,
    CiStatus,
    ClaudeEditRequest,
    ClaudeOutcome,
    CommentRequest,
    Condition,
    ConditionResult,
    PrInfo,
    PrState,
    PushRequest,
    PushResult,
    Record,
    RecordComment,
    ScanResult,
    TagKey,
)

NAMESPACE = "default"
TASK_QUEUE = "wfu"
CLAUDE_TASK_QUEUE = "wfu-claude"
"""Only claude_edit; its worker runs at most one activity at a time."""

WAIT_FOR_UPSTREAM = "WaitForUpstream"
"""``run(key: TagKey, carried: WfuState | None = None) -> Phase``; workflow ID
``TagKey.workflow_id``; returns the terminal phase (DONE or GONE)."""
RECONCILE = "Reconcile"
"""``run() -> None``: scan_master, ensure_wait_workflows,
render_tracking_issue."""
RECONCILE_SCHEDULE_ID = "wfu-reconcile"
STATE_QUERY = "state"
"""Query on WaitForUpstream returning its ``WfuState``."""

SA_STATE = SearchAttributeKey.for_keyword("WfuState")
"""The current ``Phase`` value."""
SA_KEY = SearchAttributeKey.for_keyword("WfuKey")
"""``TagKey.key``."""

SCAN_MASTER = "scan_master"
CHECK_CONDITION = "check_condition"
ENSURE_WAIT_WORKFLOWS = "ensure_wait_workflows"
FIND_RECORD_FOR_KEY = "find_record_for_key"
PROBE_GITHUB = "probe_github"
CLAUDE_EDIT = "claude_edit"
PUSH_BRANCH = "push_branch"
OPEN_OR_UPDATE_PR = "open_or_update_pr"
CI_STATUS = "ci_status"
PR_STATE = "pr_state"
COMMENT = "comment"
CONVERT_TO_DRAFT = "convert_to_draft"
WRITE_RECORD = "write_record"
RENDER_TRACKING_ISSUE = "render_tracking_issue"
HOLD_BEFORE_EDIT = "hold_before_edit"


@activity.defn(name=SCAN_MASTER)
async def scan_master() -> ScanResult:
    """Parse master's tags and lock. Raises SuspiciousScan per design §2.1."""
    raise NotImplementedError


@activity.defn(name=CHECK_CONDITION)
async def check_condition(key: TagKey) -> ConditionResult:
    """Judge the key's condition, through the evidence cache. Raises
    RefNotFound on an upstream 404."""
    raise NotImplementedError


@activity.defn(name=ENSURE_WAIT_WORKFLOWS)
async def ensure_wait_workflows(keys: list[TagKey]) -> int:
    """Start WaitForUpstream for every key without a running one; returns the
    number started. A failed start does not stop the others."""
    raise NotImplementedError


@activity.defn(name=FIND_RECORD_FOR_KEY)
async def find_record_for_key(key: TagKey) -> Record:
    raise NotImplementedError


@activity.defn(name=PROBE_GITHUB)
async def probe_github() -> None:
    """Mint a token; raises GitHubAuthFailed when that fails."""
    raise NotImplementedError


@activity.defn(name=CLAUDE_EDIT)
async def claude_edit(req: ClaudeEditRequest) -> ClaudeOutcome:
    """Relay one job to the runner. Heartbeat details are ``RelayHeartbeat``;
    a heartbeat timeout's ``last_heartbeat_details`` carry the sessions
    started."""
    raise NotImplementedError


@activity.defn(name=PUSH_BRANCH)
async def push_branch(req: PushRequest) -> PushResult:
    """Design §5.1. Raises KeyGone, ConditionNotMet, PrClosed,
    PolicyViolation, LocalLintFailed (not when ``final``),
    PatchDoesNotApply, LeaseRejected."""
    raise NotImplementedError


@activity.defn(name=OPEN_OR_UPDATE_PR)
async def open_or_update_pr(key: TagKey, draft: bool, log: AttemptLog) -> PrInfo:
    """Open the key's PR (reviewer requested, marker comment with ``log``) or
    update its marker. Raises ConditionNotMet."""
    raise NotImplementedError


@activity.defn(name=CI_STATUS)
async def ci_status(key: TagKey, head: str) -> CiStatus:
    raise NotImplementedError


@activity.defn(name=PR_STATE)
async def pr_state(key: TagKey) -> PrState:
    raise NotImplementedError


@activity.defn(name=COMMENT)
async def comment(req: CommentRequest) -> None:
    raise NotImplementedError


@activity.defn(name=CONVERT_TO_DRAFT)
async def convert_to_draft(key: TagKey) -> None:
    raise NotImplementedError


@activity.defn(name=WRITE_RECORD)
async def write_record(record: RecordComment) -> None:
    """Create or update the key's record comment on the tracking issue, then
    refresh the tracking issue table best-effort: a refresh that fails or
    exceeds ``timing.RECORD_RENDER_TIMEOUT`` is logged and does not fail the
    activity."""
    raise NotImplementedError


@activity.defn(name=RENDER_TRACKING_ISSUE)
async def render_tracking_issue() -> None:
    """Rewrite the tracking issue body as the table derived from the
    records."""
    raise NotImplementedError


@activity.defn(name=HOLD_BEFORE_EDIT)
async def hold_before_edit() -> bool:
    """Whether the hold switch is on (``wfu.hold``): keys are HELD before a
    Claude edit, a push, or a PR create or update."""
    raise NotImplementedError


def _retry(
    first: timedelta,
    maximum: timedelta | None,
    attempts: int,
    non_retryable: tuple[str, ...],
) -> RetryPolicy:
    return RetryPolicy(
        initial_interval=first,
        maximum_interval=maximum,
        maximum_attempts=attempts,
        non_retryable_error_types=list(non_retryable),
    )


def activity_options(name: str, condition: Condition | None = None) -> dict[str, Any]:
    """Keyword arguments for ``workflow.execute_activity`` of activity
    ``name``: task queue, timeouts and retry policy, from ``wfu.timing`` as
    it is at call time.

    ``condition`` selects check_condition's longer timeout for ``version``.
    GitHubAuthFailed is non-retryable for every activity that calls GitHub.
    claude_edit's retries are capped by the relay (``RunnerBusy``,
    ``RunnerFailed``); its policy's attempt limit only backstops them.
    """
    t = timing
    github = (errors.GITHUB_AUTH_FAILED,)
    push = {
        "start_to_close_timeout": t.PUSH_TIMEOUT,
        "heartbeat_timeout": t.PUSH_HEARTBEAT,
        "retry_policy": _retry(
            t.PUSH_RETRY_FIRST,
            t.PUSH_RETRY_MAX,
            t.PUSH_MAX_ATTEMPTS,
            github
            + (
                errors.POLICY_VIOLATION,
                errors.LOCAL_LINT_FAILED,
                errors.PATCH_DOES_NOT_APPLY,
                errors.LEASE_REJECTED,
                errors.CONDITION_NOT_MET,
                errors.PR_CLOSED,
                errors.KEY_GONE,
                errors.HELD_BEFORE_EDIT,
            ),
        ),
    }
    notice = {
        "start_to_close_timeout": t.NOTICE_TIMEOUT,
        "retry_policy": _retry(
            t.PR_STATE_RETRY_FIRST,
            t.PR_STATE_RETRY_MAX,
            t.READ_MAX_ATTEMPTS,
            github + (errors.TRACKING_ISSUE_UNAVAILABLE,),
        ),
    }
    table: dict[str, dict[str, Any]] = {
        SCAN_MASTER: {
            "start_to_close_timeout": t.SCAN_MASTER_TIMEOUT,
            "schedule_to_close_timeout": t.SCAN_MASTER_SCHEDULE_TO_CLOSE,
            "retry_policy": _retry(
                t.SCAN_MASTER_RETRY_FIRST, t.SCAN_MASTER_RETRY_MAX, 0, github
            ),
        },
        CHECK_CONDITION: {
            "start_to_close_timeout": (
                t.CHECK_CONDITION_VERSION_TIMEOUT
                if condition == Condition.VERSION
                else t.CHECK_CONDITION_TIMEOUT
            ),
            "schedule_to_close_timeout": t.CHECK_CONDITION_SCHEDULE_TO_CLOSE,
            "heartbeat_timeout": t.CHECK_CONDITION_HEARTBEAT,
            "retry_policy": _retry(
                t.CHECK_CONDITION_RETRY_FIRST,
                t.CHECK_CONDITION_RETRY_MAX,
                0,
                github + (errors.REF_NOT_FOUND,),
            ),
        },
        ENSURE_WAIT_WORKFLOWS: {"start_to_close_timeout": t.ENSURE_WORKFLOWS_TIMEOUT},
        FIND_RECORD_FOR_KEY: {
            "start_to_close_timeout": t.FIND_RECORD_TIMEOUT,
            "retry_policy": _retry(
                t.FIND_RECORD_RETRY_FIRST,
                t.FIND_RECORD_RETRY_MAX,
                t.READ_MAX_ATTEMPTS,
                github,
            ),
        },
        PROBE_GITHUB: {
            "start_to_close_timeout": t.PROBE_GITHUB_TIMEOUT,
            "retry_policy": RetryPolicy(maximum_attempts=1),
        },
        CLAUDE_EDIT: {
            "task_queue": CLAUDE_TASK_QUEUE,
            "start_to_close_timeout": t.CLAUDE_EDIT_TIMEOUT,
            "heartbeat_timeout": t.CLAUDE_EDIT_HEARTBEAT,
            "retry_policy": _retry(
                t.CLAUDE_EDIT_RETRY_FIRST,
                None,
                t.CLAUDE_EDIT_MAX_RUNS + t.CLAUDE_EDIT_MAX_BUSY,
                github
                + (
                    errors.CLAUDE_USAGE_LIMIT,
                    errors.CLAUDE_AUTH_FAILED,
                    errors.CLAUDE_BILLING,
                    errors.CLAUDE_NO_CHANGE,
                    errors.CLAUDE_BUDGET_EXCEEDED,
                    errors.POLICY_VIOLATION,
                    errors.INVALID_REQUEST,
                    errors.HELD_BEFORE_EDIT,
                ),
            ),
        },
        PUSH_BRANCH: push,
        OPEN_OR_UPDATE_PR: push,
        CI_STATUS: {
            "start_to_close_timeout": t.CI_STATUS_TIMEOUT,
            "retry_policy": _retry(
                t.CI_STATUS_RETRY_FIRST,
                t.CI_STATUS_RETRY_MAX,
                t.READ_MAX_ATTEMPTS,
                github,
            ),
        },
        PR_STATE: {
            "start_to_close_timeout": t.PR_STATE_TIMEOUT,
            "retry_policy": _retry(
                t.PR_STATE_RETRY_FIRST,
                t.PR_STATE_RETRY_MAX,
                t.READ_MAX_ATTEMPTS,
                github,
            ),
        },
        COMMENT: notice,
        CONVERT_TO_DRAFT: notice,
        WRITE_RECORD: notice,
        RENDER_TRACKING_ISSUE: notice,
        HOLD_BEFORE_EDIT: {
            "start_to_close_timeout": t.FIND_RECORD_TIMEOUT,
            "retry_policy": _retry(
                t.FIND_RECORD_RETRY_FIRST,
                t.FIND_RECORD_RETRY_MAX,
                t.READ_MAX_ATTEMPTS,
                (),
            ),
        },
    }
    return {"task_queue": TASK_QUEUE} | table[name]
