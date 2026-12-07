"""Every duration and count the workflows and activities use (design §3).

Passed through the workflow sandbox (``with_passthrough_modules("wfu.timing")``)
so tests can patch these attributes; read them as ``timing.X`` at use time,
never bind them at import.
"""

from datetime import timedelta

# WAITING and reconcile
POLL_INTERVAL = timedelta(hours=12)
POLL_JITTER = timedelta(hours=1)
"""Maximum deviation either side of POLL_INTERVAL; the jitter is a hash of
the key and the poll number."""
RECONCILE_INTERVAL = timedelta(hours=12)

# Evidence cache (design §2.3)
EVIDENCE_REFRESH_MIN = timedelta(hours=12)
"""check_condition refreshes the cache at most once per this interval."""
EVIDENCE_REUSE_MAX_AGE = timedelta(hours=6)
"""PREPARE, push and PR activities reuse younger evidence, else refresh it."""
CONDITION_RECHECK = timedelta(days=1)
"""Re-check interval in WAIT_CI and AWAIT_REVIEW."""

# WAIT_CI
CI_POLL_FIRST = timedelta(minutes=2)
CI_POLL_FAST = timedelta(minutes=1)
CI_POLL_FAST_UNTIL = timedelta(minutes=30)
"""Polls are CI_POLL_FIRST after the push, then every CI_POLL_FAST until
CI_POLL_FAST_UNTIL after the push, then every CI_POLL_SLOW."""
CI_POLL_SLOW = timedelta(minutes=5)
CI_NO_RUN_AFTER = timedelta(minutes=10)
CI_CEILING = timedelta(hours=6)
"""Counted from WfuState.wait_ci_started_at."""

# AWAIT_REVIEW
AWAIT_REVIEW_POLL = timedelta(minutes=30)
AWAIT_REVIEW_FAST_FOR = timedelta(days=7)
"""AWAIT_REVIEW_POLL until await_review_started_at + this, then
AWAIT_REVIEW_SLOW_POLL."""
AWAIT_REVIEW_SLOW_POLL = timedelta(hours=6)

# Parked phases
PARKED_POLL = timedelta(hours=6)
GITHUB_AUTH_PROBE = timedelta(hours=6)
CLAUDE_AUTH_RETRY = timedelta(hours=12)
HOLD_POLL = timedelta(hours=1)
"""How often a HELD key re-reads the hold switch."""

# ClaudeUsageLimit: sleep clamp(reset_at + MARGIN, MIN, MAX), FALLBACK
# without reset_at.
USAGE_LIMIT_MARGIN = timedelta(minutes=5)
USAGE_LIMIT_MIN = timedelta(minutes=5)
USAGE_LIMIT_MAX = timedelta(days=8)
USAGE_LIMIT_FALLBACK = timedelta(hours=1)

# Generic failure rule for pure reads: doubling sleeps, same phase.
READ_FAILURE_BACKOFF_FIRST = timedelta(minutes=30)
READ_FAILURE_BACKOFF_MAX = timedelta(hours=6)

# Counts
MAX_ATTEMPTS = 3
MAX_SESSIONS = 6
FRESH_BASE_AFTER = 20
"""Master commits since base_sha above which a red attempt starts afresh."""
BASE_MAX_BEHIND = 200
SCAN_MAX_DISAPPEARED = 3
LAST_PUSHABLE_MAX_LINES = 500
CAN_TEST_ITERATIONS: int | None = None
"""Loop iterations after which a run continues-as-new regardless of the
server's suggestion; None in production, set by tests."""

# Activities: start_to_close, heartbeat, retry
SCAN_MASTER_TIMEOUT = timedelta(minutes=5)
SCAN_MASTER_RETRY_FIRST = timedelta(seconds=30)
SCAN_MASTER_RETRY_MAX = timedelta(minutes=30)
SCAN_MASTER_SCHEDULE_TO_CLOSE = timedelta(hours=24)

CHECK_CONDITION_TIMEOUT = timedelta(minutes=3)
CHECK_CONDITION_VERSION_TIMEOUT = timedelta(minutes=15)
CHECK_CONDITION_HEARTBEAT = timedelta(seconds=30)
CHECK_CONDITION_RETRY_FIRST = timedelta(seconds=30)
CHECK_CONDITION_RETRY_MAX = timedelta(hours=1)
CHECK_CONDITION_SCHEDULE_TO_CLOSE = timedelta(days=2)

ENSURE_WORKFLOWS_TIMEOUT = timedelta(minutes=2)

# Also hold_before_edit's timeout and retry: both are short reads.
FIND_RECORD_TIMEOUT = timedelta(minutes=1)
FIND_RECORD_RETRY_FIRST = timedelta(seconds=10)
FIND_RECORD_RETRY_MAX = timedelta(minutes=10)

PROBE_GITHUB_TIMEOUT = timedelta(minutes=1)

CLAUDE_EDIT_TIMEOUT = timedelta(minutes=45)
CLAUDE_EDIT_HEARTBEAT = timedelta(minutes=1)
CLAUDE_EDIT_RETRY_FIRST = timedelta(seconds=30)
CLAUDE_EDIT_MAX_RUNS = 2
"""Attempts that reach the runner; RunnerBusy refusals don't count."""
CLAUDE_EDIT_MAX_BUSY = 10
RUNNER_HEARTBEAT = timedelta(seconds=20)

PUSH_TIMEOUT = timedelta(minutes=20)
PUSH_HEARTBEAT = timedelta(seconds=30)
PUSH_RETRY_FIRST = timedelta(seconds=10)
PUSH_RETRY_MAX = timedelta(minutes=10)
PUSH_MAX_ATTEMPTS = 5

CI_STATUS_TIMEOUT = timedelta(minutes=1)
CI_STATUS_RETRY_FIRST = timedelta(seconds=10)
CI_STATUS_RETRY_MAX = timedelta(minutes=5)

PR_STATE_TIMEOUT = timedelta(minutes=1)
PR_STATE_RETRY_FIRST = timedelta(seconds=10)
PR_STATE_RETRY_MAX = timedelta(minutes=30)

NOTICE_TIMEOUT = timedelta(minutes=2)
"""comment, convert_to_draft, write_record, render_tracking_issue."""
RECORD_RENDER_TIMEOUT = timedelta(seconds=45)
"""Bound on write_record's table refresh, which shares NOTICE_TIMEOUT with the
record write before it: a slow render, or a queue behind the render lock,
costs the activity at most this."""

READ_MAX_ATTEMPTS = 5
"""Attempts of find_record_for_key, ci_status, pr_state and the notice
activities before the generic failure rule applies."""
