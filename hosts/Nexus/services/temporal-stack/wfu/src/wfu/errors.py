"""ApplicationError types raised by activities (design §3.4) and their details.

An activity raises ``ApplicationError(message, details, type=<constant>)``,
with ``details`` the dataclass named below for that type, or none. Retry
behaviour comes from the retry policies in ``wfu.api``, not from
``non_retryable`` on the error, except where a docstring here says so.
The workflow reads the type from ``ActivityError.cause`` and decodes the
details with ``details_of``.
"""

from dataclasses import dataclass
from datetime import datetime
from typing import TypeVar

from temporalio.converter import value_to_type
from temporalio.exceptions import ApplicationError

from wfu.models import CiFacts

GITHUB_TRANSIENT = "GitHubTransient"
"""5xx, timeouts, rate limits; raised with ``next_retry_delay`` from
``retry-after`` / ``x-ratelimit-reset`` when GitHub sends one."""
GITHUB_AUTH_FAILED = "GitHubAuthFailed"
REF_NOT_FOUND = "RefNotFound"
SUSPICIOUS_SCAN = "SuspiciousScan"
KEY_GONE = "KeyGone"
CONDITION_NOT_MET = "ConditionNotMet"
PR_CLOSED = "PrClosed"
"""Details: ``PrClosedDetails``."""
CLAUDE_USAGE_LIMIT = "ClaudeUsageLimit"
"""Details: ``UsageLimitDetails``."""
CLAUDE_AUTH_FAILED = "ClaudeAuthFailed"
"""Details: ``SessionDetails``."""
CLAUDE_BILLING = "ClaudeBilling"
"""Details: ``SessionDetails``."""
CLAUDE_NO_CHANGE = "ClaudeNoChange"
"""Details: ``SessionDetails``."""
CLAUDE_BUDGET_EXCEEDED = "ClaudeBudgetExceeded"
"""Details: ``SessionDetails``."""
RUNNER_BUSY = "RunnerBusy"
"""Details: ``SessionDetails``. Retryable; never starts a session. Raised
with ``non_retryable=True`` at the ``timing.CLAUDE_EDIT_MAX_BUSY``-th
refusal."""
RUNNER_FAILED = "RunnerFailed"
"""Details: ``SessionDetails``. The runner crashed, broke the protocol or
returned malformed output. Retryable; raised with ``non_retryable=True``
once ``timing.CLAUDE_EDIT_MAX_RUNS`` runs have reached the runner."""
POLICY_VIOLATION = "PolicyViolation"
"""Details: ``PolicyDetails``."""
PATCH_DOES_NOT_APPLY = "PatchDoesNotApply"
LOCAL_LINT_FAILED = "LocalLintFailed"
"""Details: ``LintDetails``."""
LEASE_REJECTED = "LeaseRejected"
TRACKING_ISSUE_UNAVAILABLE = "TrackingIssueUnavailable"
"""Raised by write_record and render_tracking_issue when the tracking issue
is closed, locked or deleted; the workflow parks with
``ParkReason.TRACKING_ISSUE_UNAVAILABLE``."""
HELD_BEFORE_EDIT = "HeldBeforeEdit"
"""Raised non-retryable by claude_edit (with ``SessionDetails`` last, as its
other errors before the runner), push_branch and open_or_update_pr before any
effect while the hold switch is on (``wfu.hold``)."""
INVALID_REQUEST = "InvalidRequest"
"""Details: ``SessionDetails``, the job's session total so far (earlier
attempts' ``RelayHeartbeat.sessions_started``, not necessarily 0).
claude_edit's request contradicts the contract or the repo (attempt out of
range, missing job_id or base_sha, the key has no site at base_sha); raised
non-retryable before this attempt starts a session. The workflow
re-derives at PREPARE."""


@dataclass(frozen=True)
class PrClosedDetails:
    merged: bool


@dataclass(frozen=True)
class SessionDetails:
    """``sessions_started`` as in ``ClaudeOutcome``: the total for the job_id
    across activity retries, this attempt included."""

    sessions_started: int


@dataclass(frozen=True)
class UsageLimitDetails:
    """``reset_at`` is None when the limit came without a reset time."""

    sessions_started: int
    reset_at: datetime | None


@dataclass(frozen=True)
class PolicyDetails:
    """``rules`` are gate rule ids in ``[a-z_]{1,40}``; ``paths`` the
    offending repo paths. ``sessions_started`` is set when claude_edit raises
    it (as in ``SessionDetails``), 0 from push_branch."""

    rules: list[str]
    paths: list[str]
    sessions_started: int = 0


@dataclass(frozen=True)
class LintDetails:
    facts: CiFacts


T = TypeVar("T")


def details_of(err: ApplicationError, cls: type[T]) -> T:
    """The error's first detail converted to ``cls``.

    Raises IndexError when the error carries no details.
    """
    return value_to_type(cls, err.details[0])
