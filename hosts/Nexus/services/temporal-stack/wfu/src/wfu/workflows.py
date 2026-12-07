"""The WaitForUpstream and Reconcile workflows (design §3.1, §3.2).

WaitForUpstream runs one phase per loop iteration and continues-as-new at
every phase boundary, when the server suggests it, and after
``timing.CAN_TEST_ITERATIONS`` iterations when that is set. Its only state is
the carried ``WfuState``; activities re-derive what they rely on. No activity
failure fails the workflow (the generic failure rule, design §3.2).
"""

import asyncio
import hashlib
from collections.abc import Awaitable, Callable
from datetime import timedelta
from enum import Enum
from typing import Any

from temporalio import workflow
from temporalio.converter import value_to_type
from temporalio.exceptions import (
    ActivityError,
    ApplicationError,
    CancelledError,
    TimeoutError,
)

from wfu import api, errors, policy, timing
from wfu.errors import (
    LintDetails,
    PolicyDetails,
    PrClosedDetails,
    SessionDetails,
    UsageLimitDetails,
)
from wfu.models import (
    AttemptEntry,
    AttemptLog,
    CiFacts,
    CiState,
    ClaudeEditRequest,
    ClaudeStatus,
    CommentKind,
    CommentRequest,
    ConditionResult,
    LastPushable,
    ParkReason,
    Phase,
    PrInfo,
    PrStatus,
    PushRequest,
    Record,
    RecordComment,
    RecordNote,
    RelayHeartbeat,
    ScanResult,
    TagKey,
    Verdict,
    WfuState,
)

_STUBS = {
    api.SCAN_MASTER: api.scan_master,
    api.CHECK_CONDITION: api.check_condition,
    api.ENSURE_WAIT_WORKFLOWS: api.ensure_wait_workflows,
    api.FIND_RECORD_FOR_KEY: api.find_record_for_key,
    api.PROBE_GITHUB: api.probe_github,
    api.CLAUDE_EDIT: api.claude_edit,
    api.PUSH_BRANCH: api.push_branch,
    api.OPEN_OR_UPDATE_PR: api.open_or_update_pr,
    api.CI_STATUS: api.ci_status,
    api.PR_STATE: api.pr_state,
    api.COMMENT: api.comment,
    api.CONVERT_TO_DRAFT: api.convert_to_draft,
    api.WRITE_RECORD: api.write_record,
    api.RENDER_TRACKING_ISSUE: api.render_tracking_issue,
    api.HOLD_BEFORE_EDIT: api.hold_before_edit,
}

_TERMINAL = (Phase.DONE, Phase.GONE)
_CLOSING = (Phase.DONE, Phase.GONE, Phase.REJECTED, Phase.HUMAN_TOOK_OVER)
"""Phases that end the key's #590 record: it is rewritten with them, and
PREPARE ignores a record in one of them."""
_UNCOUNTED = (Phase.EDIT, Phase.PUSH, Phase.AUTH_PARKED_CLAUDE)
"""Phases whose attempt is in progress, not yet counted (AUTH_PARKED_GITHUB
too when it returns to one of them)."""


def poll_jitter(key: TagKey, poll: int) -> timedelta:
    """Deterministic offset in ±``timing.POLL_JITTER`` for the key's
    ``poll``-th WAITING poll."""
    h = int(hashlib.sha256(f"{key.key}#{poll}".encode()).hexdigest()[:8], 16)
    return timing.POLL_JITTER * (h / 0xFFFFFFFF * 2 - 1)


def ci_poll_offset(step: int) -> timedelta:
    """Delay after the push of WAIT_CI's ``step``-th poll (contract decision
    5): CI_POLL_FIRST, then every CI_POLL_FAST until CI_POLL_FAST_UNTIL, then
    every CI_POLL_SLOW."""
    fast_steps = (
        timing.CI_POLL_FAST_UNTIL - timing.CI_POLL_FIRST
    ) // timing.CI_POLL_FAST
    return (
        timing.CI_POLL_FIRST
        + min(step, fast_steps) * timing.CI_POLL_FAST
        + max(0, step - fast_steps) * timing.CI_POLL_SLOW
    )


NOTES_MAX = 1000


def attempt_notes(summary: str, risk_notes: str) -> str:
    """``AttemptEntry.notes`` from Claude's summary and risk notes (as the
    relay sanitised them), cut to ``NOTES_MAX`` characters."""
    parts = [summary.strip()]
    if risk_notes.strip():
        parts.append(f"Risks: {risk_notes.strip()}")
    return "\n\n".join(p for p in parts if p)[:NOTES_MAX]


def _error_type(err: ActivityError) -> str | None:
    cause = err.cause
    return cause.type if isinstance(cause, ApplicationError) else None


def _details[T](err: ActivityError, cls: type[T]) -> T | None:
    """The failure's details as ``cls``, or None when it has none or they do
    not decode: a bad detail must not fail the workflow task."""
    cause = err.cause
    if not isinstance(cause, ApplicationError) or not cause.details:
        return None
    try:
        return errors.details_of(cause, cls)
    except (TypeError, ValueError, KeyError):
        workflow.logger.warning("undecodable %s details", cause.type)
        return None


_SESSION_DETAILS: dict[str, type] = {
    errors.CLAUDE_AUTH_FAILED: SessionDetails,
    errors.CLAUDE_BILLING: SessionDetails,
    errors.CLAUDE_NO_CHANGE: SessionDetails,
    errors.CLAUDE_BUDGET_EXCEEDED: SessionDetails,
    errors.RUNNER_BUSY: SessionDetails,
    errors.RUNNER_FAILED: SessionDetails,
    errors.INVALID_REQUEST: SessionDetails,
    errors.CLAUDE_USAGE_LIMIT: UsageLimitDetails,
    errors.POLICY_VIOLATION: PolicyDetails,
}
"""The details type that carries ``sessions_started``, per claude_edit
failure type (errors.py)."""


_NO_SESSION = frozenset(
    {
        errors.GITHUB_TRANSIENT,
        errors.PATCH_DOES_NOT_APPLY,
        errors.LEASE_REJECTED,
        errors.REF_NOT_FOUND,
        errors.CONDITION_NOT_MET,
        errors.GITHUB_AUTH_FAILED,
        errors.HELD_BEFORE_EDIT,
    }
)
"""claude_edit failures the relay raises only before it connects to the
runner (claude_relay: prepare_bundle, prompt_context, the CI facts); every
failure after the connection carries a sessions detail."""


def _sessions_started(err: ActivityError) -> int:
    """Sessions a failed claude_edit reports, from its error details or, after
    a timeout, its last heartbeat. Any other failure counts as
    ``timing.CLAUDE_EDIT_MAX_RUNS`` sessions, the most one activity can run,
    so that ``MAX_SESSIONS`` ends a loop of failures the workflow cannot
    account for."""
    cause = err.cause
    if isinstance(cause, ApplicationError):
        if cause.type in _NO_SESSION:
            # The relay appends the job's sessions so far to core's error as
            # its last detail (core's own details, if any, come first).
            if not cause.details:
                return 0
            try:
                return value_to_type(SessionDetails, cause.details[-1]).sessions_started
            except (TypeError, ValueError, KeyError):
                return 0
        cls = _SESSION_DETAILS.get(cause.type or "")
        if cls is not None:
            details = _details(err, cls)
            return details.sessions_started if details is not None else 0
    elif isinstance(cause, TimeoutError) and cause.last_heartbeat_details:
        try:
            beat = value_to_type(RelayHeartbeat, cause.last_heartbeat_details[0])
        except (TypeError, ValueError, KeyError):
            pass
        else:
            return beat.sessions_started
    return timing.CLAUDE_EDIT_MAX_RUNS


class _Presence(Enum):
    PRESENT = 1
    ABSENT_ONCE = 2
    GONE = 3


@workflow.defn(name=api.WAIT_FOR_UPSTREAM)
class WaitForUpstream:
    """One wait per ``TagKey``; workflow ID ``TagKey.workflow_id``.

    Returns DONE or GONE. Parked phases loop until the user acts. A carried
    state for another key is ignored. Cancelling records ``cancelled``
    best-effort and ends the run CANCELLED.
    """

    @workflow.init
    def __init__(self, key: TagKey, carried: WfuState | None = None) -> None:
        self._s = (
            carried if carried is not None and carried.key == key else WfuState(key)
        )
        self._published: Phase | None = None
        self._backed_off = False
        self._handlers: dict[Phase, Callable[[], Awaitable[None]]] = {
            Phase.WAITING: self._waiting,
            Phase.PREPARE: self._prepare,
            Phase.EDIT: self._edit,
            Phase.PUSH: self._push,
            Phase.FINAL: self._final,
            Phase.WAIT_CI: self._wait_ci,
            Phase.AWAIT_REVIEW: self._await_review,
            Phase.NEEDS_HUMAN: self._parked,
            Phase.HUMAN_TOOK_OVER: self._parked,
            Phase.REJECTED: self._parked,
            Phase.AUTH_PARKED_GITHUB: self._auth_parked_github,
            Phase.AUTH_PARKED_CLAUDE: self._auth_parked_claude,
            Phase.HELD: self._held,
        }

    @workflow.query(name=api.STATE_QUERY)
    def state(self) -> WfuState:
        return self._s

    @workflow.run
    async def run(self, key: TagKey, carried: WfuState | None = None) -> Phase:
        iterations = 0
        try:
            while True:
                phase = self._s.phase
                self._publish()
                if phase in _TERMINAL:
                    return phase
                self._backed_off = False
                await self._handlers[phase]()
                iterations += 1
                # A handler may replace the state (PREPARE re-derives it).
                s = self._s
                if s.phase != phase and s.phase in _CLOSING and s.record_written:
                    await self._close_record()
                if s.phase in _TERMINAL:
                    self._publish()
                    return s.phase
                # The backoff grows while every iteration of a phase fails.
                if s.phase != phase or not self._backed_off:
                    s.read_backoff_step = 0
                if (
                    s.phase != phase
                    or workflow.info().is_continue_as_new_suggested()
                    or (
                        timing.CAN_TEST_ITERATIONS is not None
                        and iterations >= timing.CAN_TEST_ITERATIONS
                    )
                ):
                    workflow.continue_as_new(args=[s.key, s])
        except asyncio.CancelledError:
            s = self._s
            # A park's record stays: only the owner deleting it un-parks the
            # key (M-29), and a restart parks again from it.
            parked = Phase.NEEDS_HUMAN in (s.phase, s.auth_return_phase)
            if Phase.HELD in (s.phase, s.auth_return_phase):
                s.park_reason = None
            record = self._record(
                Phase.CANCELLED, RecordNote.CANCELLED, uncounted=self._uncounted()
            )
            s.phase = Phase.CANCELLED
            self._publish()
            if not parked:
                try:
                    await self._run(api.WRITE_RECORD, record)
                except ActivityError:
                    workflow.logger.warning("recording the cancellation failed")
            raise

    def _publish(self) -> None:
        if self._published == self._s.phase:
            return
        updates = [api.SA_STATE.value_set(self._s.phase.value)]
        if self._published is None:
            updates.append(api.SA_KEY.value_set(self._s.key.key))
        workflow.upsert_search_attributes(updates)
        self._published = self._s.phase

    # Activity plumbing

    async def _run(self, name: str, *args: Any) -> Any:
        """Execute an activity; a cancellation surfaces as
        asyncio.CancelledError, every other failure as ActivityError."""
        condition = self._s.key.condition if name == api.CHECK_CONDITION else None
        try:
            return await workflow.execute_activity(
                _STUBS[name], args=list(args), **api.activity_options(name, condition)
            )
        except ActivityError as err:
            if isinstance(err.cause, CancelledError):
                raise asyncio.CancelledError() from err
            raise

    async def _read(self, name: str, *args: Any) -> Any:
        """A pure read. On failure: GitHubAuthFailed parks AUTH_PARKED(github),
        TrackingIssueUnavailable parks NEEDS_HUMAN (K08), anything else sleeps
        the generic backoff and stays in the phase. Returns None after any
        failure, and the caller returns."""
        try:
            result = await self._run(name, *args)
        except ActivityError as err:
            kind = _error_type(err)
            if kind == errors.GITHUB_AUTH_FAILED:
                self._auth_github()
            elif kind == errors.TRACKING_ISSUE_UNAVAILABLE:
                await self._park(ParkReason.TRACKING_ISSUE_UNAVAILABLE)
            else:
                await self._backoff()
            return None
        return result

    async def _backoff(self) -> None:
        s = self._s
        self._backed_off = True
        delay = min(
            timing.READ_FAILURE_BACKOFF_FIRST * 2**s.read_backoff_step,
            timing.READ_FAILURE_BACKOFF_MAX,
        )
        s.read_backoff_step += 1
        await workflow.sleep(delay)

    async def _notice(
        self,
        kind: CommentKind,
        notice_id: str,
        reason: ParkReason | None = None,
        facts: CiFacts | None = None,
    ) -> bool:
        """Best-effort comment. False when GitHub auth failed: the workflow is
        then AUTH_PARKED(github), returning to the current phase, which repeats
        the notice; the caller returns."""
        try:
            await self._run(
                api.COMMENT, CommentRequest(self._s.key, kind, notice_id, reason, facts)
            )
        except ActivityError as err:
            if _error_type(err) == errors.GITHUB_AUTH_FAILED:
                self._auth_github()
                return False
            workflow.logger.warning("comment %s failed", notice_id)
        return True

    def _uncounted(self) -> bool:
        s = self._s
        phase = s.phase
        if phase == Phase.AUTH_PARKED_GITHUB:
            phase = s.auth_return_phase
        if phase == Phase.HELD:
            phase = s.held_from
        return phase in _UNCOUNTED

    def _uncounted_to_waiting(self) -> None:
        """Back to WAITING from an attempt that ended uncounted (the key absent
        at EDIT, or a non-final push's KeyGone or ConditionNotMet without a
        PR): records written from WAITING count only the attempts completed
        before it."""
        s = self._s
        s.attempt = max(s.attempt - 1, 0)
        s.phase = Phase.WAITING

    def _record(
        self, phase: Phase, note: RecordNote | None = None, *, uncounted: bool
    ) -> RecordComment:
        """The record; ``uncounted`` when written while ``attempt`` is still
        in progress, which then does not count as completed."""
        s = self._s
        return RecordComment(
            key=s.key,
            phase=phase,
            attempts_counted=max(s.attempt - 1, 0) if uncounted else s.attempt,
            sessions_used=s.sessions_used,
            park_reason=s.park_reason,
            last_pushable_job_id=s.last_pushable.job_id if s.last_pushable else None,
            note=note,
        )

    async def _write_record(
        self,
        phase: Phase,
        note: RecordNote | None = None,
        *,
        uncounted: bool | None = None,
    ) -> bool:
        """Write the key's record, best-effort; ``uncounted`` defaults to
        whether the current phase's attempt is in progress. Until it succeeds
        the record stays in ``pending_record`` for the parked poll to retry as
        built. Sets ``record_written`` on success. False when that parked
        AUTH_PARKED(github)."""
        s = self._s
        if uncounted is None:
            uncounted = self._uncounted()
        s.pending_record = self._record(phase, note, uncounted=uncounted)
        return await self._retry_record()

    async def _retry_record(self) -> bool:
        """Write ``pending_record``; as ``_write_record``."""
        s = self._s
        record = s.pending_record
        if record is None:
            return True
        try:
            await self._run(api.WRITE_RECORD, record)
        except ActivityError as err:
            kind = _error_type(err)
            if kind == errors.GITHUB_AUTH_FAILED:
                self._auth_github(record.phase)
                return False
            if kind == errors.TRACKING_ISSUE_UNAVAILABLE:
                # Shown until the record is written; pending_record keeps
                # the park's own reason.
                s.park_reason = ParkReason.TRACKING_ISSUE_UNAVAILABLE
            return True
        s.pending_record = None
        s.record_written = True
        if record.phase in (Phase.NEEDS_HUMAN, Phase.HELD):
            s.park_reason = record.park_reason
        return True

    async def _close_record(self) -> None:
        """Rewrite the key's record with the phase that ends it, best-effort
        (no AUTH_PARKED: DONE and GONE end the workflow)."""
        s = self._s
        try:
            await self._run(api.WRITE_RECORD, self._record(s.phase, uncounted=False))
        except ActivityError:
            workflow.logger.warning("closing record for %s failed", s.phase)
        s.record_written = False
        s.pending_record = None

    def _log(
        self, entry: AttemptEntry | None, attempts: int | None = None
    ) -> AttemptLog:
        """The PR marker's log, with ``entry`` to add to the marker's entries
        (core keeps the earlier ones); ``attempts`` (completed) defaults to
        the current attempt. Callers check ``base_sha``."""
        s = self._s
        assert s.base_sha is not None
        return AttemptLog(
            attempts=s.attempt if attempts is None else attempts,
            sessions_used=s.sessions_used,
            base_sha=s.base_sha,
            wait_ci_started_at=s.wait_ci_started_at,
            await_review_started_at=s.await_review_started_at,
            park_reason=s.park_reason,
            entries=[entry] if entry is not None else [],
        )

    async def _update_marker(
        self, attempts: int, entry: AttemptEntry | None = None
    ) -> None:
        """Refresh an existing PR's marker log (attempts completed, sessions,
        deadlines), best-effort; GitHub auth AUTH_PARKs back to the current
        phase."""
        s = self._s
        if s.pr is None or s.base_sha is None:
            return
        try:
            await self._run(
                api.OPEN_OR_UPDATE_PR,
                s.key,
                False,
                self._log(entry, attempts),
            )
        except ActivityError as err:
            if _error_type(err) == errors.GITHUB_AUTH_FAILED:
                self._auth_github()
            else:
                workflow.logger.warning("marker update failed")

    async def _count_failure(self, result: str, job_id: str, notes: str = "") -> None:
        """``_counted`` for a failure that pushed nothing, recorded in the
        PR's marker when there is one (§3.1: the log is authoritative)."""
        s = self._s
        entry = AttemptEntry(s.attempt, job_id, result, s.last_pushed_sha, notes)
        completed = s.attempt
        self._counted()
        await self._update_marker(completed, entry)

    async def _pr_created(self, opened: PrInfo) -> None:
        """WAIT_CI's clocks start at the PR's creation, since CI runs on the
        PR; the marker, written before the PR existed, gets that start."""
        s = self._s
        s.pr = opened.number
        now = workflow.now()
        s.wait_ci_started_at = s.condition_checked_at = now
        s.ci_poll_step = 0
        await self._update_marker(s.attempt)

    async def _hold(self) -> bool:
        """Read the hold switch where a phase would go on to edit, push or
        open a new PR. True when the caller must return: the key is now HELD
        with its record pending, or the read failed (as ``_read``)."""
        held = await self._read(api.HOLD_BEFORE_EDIT)
        if held is False:
            return False
        if held:
            self._enter_hold()
        return True

    def _enter_hold(self) -> None:
        """HELD from the current phase, with its record pending. The carried
        state is kept: release returns to PUSH or FINAL with their pending
        push or last pushable patch, and from any other phase goes to
        PREPARE, which drops them."""
        s = self._s
        s.held_from = s.phase
        s.phase = Phase.HELD
        s.park_reason = ParkReason.HELD_BEFORE_EDIT
        s.pending_record = self._record(Phase.HELD, uncounted=self._uncounted())
        s.condition_checked_at = workflow.now()

    async def _leave_hold(self, phase: Phase) -> None:
        """Leave HELD for ``phase``, rewriting a written HELD record with
        ``phase`` first so the table no longer shows the hold. A failed
        rewrite stays HELD for the next poll (GitHub auth: AUTH_PARKED(github)
        returning to HELD), unless the tracking issue is unavailable: the key
        then leaves with the rewrite in ``pending_record``. Leaving for
        PREPARE or WAITING ends an attempt in progress uncounted."""
        s = self._s
        uncounted = self._uncounted()
        s.park_reason = None
        if s.pending_record is None:
            rewrite = self._record(phase, uncounted=uncounted)
            try:
                await self._run(api.WRITE_RECORD, rewrite)
            except ActivityError as err:
                kind = _error_type(err)
                if kind != errors.TRACKING_ISSUE_UNAVAILABLE:
                    workflow.logger.warning("rewriting the held record failed")
                    s.park_reason = ParkReason.HELD_BEFORE_EDIT
                    if kind == errors.GITHUB_AUTH_FAILED:
                        self._auth_github()
                    return
                s.pending_record = rewrite
        else:
            # The HELD record was never written: nothing to undo.
            s.pending_record = None
        if uncounted and phase in (Phase.PREPARE, Phase.WAITING):
            s.attempt = max(s.attempt - 1, 0)
        s.phase = phase

    # Transitions shared by phases

    async def _park(
        self,
        reason: ParkReason,
        *,
        draft: bool = True,
        comment: bool = True,
        facts: CiFacts | None = None,
        note: RecordNote | None = None,
        notice: CommentRequest | None = None,
    ) -> None:
        """Park NEEDS_HUMAN, then, with a PR, convert it to draft and post
        ``notice`` (a PARKED comment by default), then write the record.

        The park is committed before any side effect, so a failure can never
        undo or re-decide it: a failed conversion leaves ``draft_pending``, an
        unposted comment ``pending_notice`` and an unwritten record
        ``record_written`` False, which the parked poll completes. A GitHub
        auth failure AUTH_PARKs, returning to NEEDS_HUMAN.
        """
        s = self._s
        uncounted = self._uncounted()
        s.phase = Phase.NEEDS_HUMAN
        s.park_reason = reason
        s.record_written = False
        s.draft_pending = False
        auth_failed = False
        if s.pr is not None and draft:
            try:
                await self._run(api.CONVERT_TO_DRAFT, s.key)
            except ActivityError as err:
                s.draft_pending = True
                note = note or RecordNote.DRAFT_FAILED
                auth_failed = _error_type(err) == errors.GITHUB_AUTH_FAILED
        if s.pr is not None and comment:
            s.pending_notice = notice or CommentRequest(
                s.key,
                CommentKind.PARKED,
                f"parked:{reason}:{s.attempt}:{s.last_pushed_sha}",
                reason,
                facts,
            )
            auth_failed = auth_failed or not await self._flush_notice()
        s.pending_record = self._record(Phase.NEEDS_HUMAN, note, uncounted=uncounted)
        if auth_failed:
            self._auth_github()
            return
        await self._retry_record()

    async def _flush_notice(self) -> bool:
        """Post ``pending_notice``, best-effort. False, keeping it pending,
        when GitHub auth failed; the caller AUTH_PARKs."""
        s = self._s
        request = s.pending_notice
        if request is None:
            return True
        try:
            await self._run(api.COMMENT, request)
        except ActivityError as err:
            if _error_type(err) == errors.GITHUB_AUTH_FAILED:
                return False
            workflow.logger.warning("comment %s failed", request.notice_id)
        s.pending_notice = None
        return True

    def _auth_github(self, return_phase: Phase | None = None) -> None:
        s = self._s
        if s.phase != Phase.AUTH_PARKED_GITHUB:
            s.auth_return_phase = return_phase or s.phase
            s.phase = Phase.AUTH_PARKED_GITHUB

    async def _auth_claude(self) -> None:
        """AUTH_PARKED(claude), committed first; then the notice and the
        record, as in ``_park``."""
        s = self._s
        uncounted = self._uncounted()
        s.park_reason = ParkReason.CLAUDE_AUTH
        s.auth_return_phase = Phase.EDIT
        s.phase = Phase.AUTH_PARKED_CLAUDE
        s.pending_notice = CommentRequest(
            s.key,
            CommentKind.CLAUDE_AUTH,
            f"claude_auth:{s.attempt}",
            ParkReason.CLAUDE_AUTH,
        )
        if not await self._flush_notice():
            self._auth_github()
            return
        await self._write_record(Phase.AUTH_PARKED_CLAUDE, uncounted=uncounted)

    def _counted(self) -> None:
        """A counted failure of the current attempt: the next attempt, or
        FINAL after the last."""
        s = self._s
        if s.attempt < timing.MAX_ATTEMPTS:
            s.attempt += 1
            s.phase = Phase.EDIT
        else:
            s.phase = Phase.FINAL

    async def _fresh_base(self) -> None:
        """The next attempt starts afresh from master's tip, regenerating the
        branch."""
        s = self._s
        scan: ScanResult | None = await self._read(api.SCAN_MASTER)
        if scan is None:
            return
        s.base_sha = scan.master_sha
        s.fresh_base = True
        self._counted()

    def _closed(self, err: ActivityError) -> None:
        """PrClosed: DONE if merged, else REJECTED (undecodable details count as
        not merged; the parked poll still reaches DONE on a merged PR)."""
        details = _details(err, PrClosedDetails)
        merged = details is not None and details.merged
        self._s.phase = Phase.DONE if merged else Phase.REJECTED

    def _presence(self, scan: ScanResult) -> _Presence:
        """Two consecutive scans on different master SHAs without the key make
        it gone (design §2.1)."""
        s = self._s
        if scan.sites_of(s.key) is not None:
            s.gone_seen_on = None
            return _Presence.PRESENT
        if s.gone_seen_on is not None and s.gone_seen_on != scan.master_sha:
            return _Presence.GONE
        s.gone_seen_on = scan.master_sha
        return _Presence.ABSENT_ONCE

    async def _gone(self) -> None:
        """The key is gone: GONE, unless its PR is open (then park once with a
        comment; design R4-N2). The PR's state is read first: merged → DONE,
        closed → GONE."""
        s = self._s
        if s.pr is not None:
            state = await self._read(api.PR_STATE, s.key)
            if state is None:
                return
            if state.pr is not None and state.pr.status == PrStatus.MERGED:
                s.phase = Phase.DONE
                return
            if state.pr is None or state.pr.status == PrStatus.CLOSED:
                s.pr = None
        if s.pr is None:
            s.phase = Phase.GONE
            return
        s.gone_notice_sent = True
        await self._park(
            ParkReason.KEY_GONE_PR_OPEN,
            draft=False,
            notice=CommentRequest(s.key, CommentKind.KEY_GONE, f"key_gone:{s.pr}"),
        )

    async def _pr_gate(self) -> bool:
        """pr_state: merged → DONE, closed → REJECTED, a non-bot commit →
        HUMAN_TOOK_OVER, no PR or another number → PREPARE. True when the
        phase may go on."""
        s = self._s
        state = await self._read(api.PR_STATE, s.key)
        if state is None:
            return False
        if state.pr is None or state.pr.number != s.pr:
            # The carried PR is not the key's: re-derive (N04).
            s.phase = Phase.PREPARE
            return False
        if state.pr.status == PrStatus.MERGED:
            s.phase = Phase.DONE
        elif state.pr.status == PrStatus.CLOSED:
            s.phase = Phase.REJECTED
        elif state.non_bot_commit:
            s.phase = Phase.HUMAN_TOOK_OVER
        else:
            return True
        return False

    async def _check(self) -> ConditionResult | None:
        """check_condition; its failures park (C08, C20) or AUTH_PARK and
        return None."""
        try:
            return await self._run(api.CHECK_CONDITION, self._s.key)
        except ActivityError as err:
            kind = _error_type(err)
            if kind == errors.GITHUB_AUTH_FAILED:
                self._auth_github()
            elif kind == errors.REF_NOT_FOUND:
                await self._park(ParkReason.REF_NOT_FOUND)
            else:
                await self._park(ParkReason.CHECK_FAILED)
            return None

    async def _recheck(self) -> bool:
        """The daily condition re-check of WAIT_CI and AWAIT_REVIEW (F12).
        True when the phase may go on."""
        s = self._s
        now = workflow.now()
        if (
            s.condition_checked_at
            and now - s.condition_checked_at < timing.CONDITION_RECHECK
        ):
            return True
        result = await self._check()
        if result is None:
            return False
        s.condition_checked_at = now
        if result.verdict == Verdict.MET:
            return True
        await self._park(
            ParkReason.CONDITION_FLAPPED
            if result.verdict == Verdict.PENDING
            else ParkReason.CONDITION_NEEDS_HUMAN
        )
        return False

    async def _open_pr(
        self, draft: bool, job_id: str | None, notes: str = ""
    ) -> PrInfo | None:
        """open_or_update_pr, with the pushed attempt's entry (none for an
        adopted branch, whose attempt is already recorded); ConditionNotMet →
        WAITING, PrClosed → DONE/REJECTED, LeaseRejected → HUMAN_TOOK_OVER,
        auth → AUTH_PARKED, anything else parks. None when the phase
        changed."""
        s = self._s
        if s.base_sha is None:
            s.phase = Phase.PREPARE
            return None
        entry = (
            AttemptEntry(s.attempt, job_id, "pushed", s.last_pushed_sha, notes)
            if job_id is not None
            else None
        )
        try:
            return await self._run(
                api.OPEN_OR_UPDATE_PR, s.key, draft, self._log(entry)
            )
        except ActivityError as err:
            kind = _error_type(err)
            if kind == errors.GITHUB_AUTH_FAILED:
                # pending_push stays for the return to PUSH or FINAL.
                self._auth_github()
                return None
            if kind == errors.HELD_BEFORE_EDIT:
                # As above, for the release.
                self._enter_hold()
                return None
            s.pending_push = None
            if kind == errors.CONDITION_NOT_MET and draft:
                # FINAL's patch is on the branch: park rather than wait, so a
                # later adoption cannot reopen it as a ready attempt-1 PR.
                await self._park(
                    ParkReason.CONDITION_FLAPPED, note=RecordNote.FINAL_PUSHED
                )
            elif kind == errors.CONDITION_NOT_MET:
                s.phase = Phase.WAITING
            elif kind == errors.PR_CLOSED:
                self._closed(err)
            elif kind == errors.LEASE_REJECTED:
                s.phase = Phase.HUMAN_TOOK_OVER
            else:
                await self._park(ParkReason.SIDE_EFFECT_FAILED)
            return None

    def _pushed(self, head: str) -> None:
        s = self._s
        if head != s.last_pushed_sha:
            now = workflow.now()
            s.wait_ci_started_at = now
            s.condition_checked_at = now
            s.ci_poll_step = 0
            s.infra_notice_sent = False
            s.ci_run = None
        s.last_pushed_sha = head
        s.last_pushable = None
        # Only now: until the regenerated branch is pushed, the next attempt
        # must still start from base_sha, not the old bot head.
        s.fresh_base = False

    # Phases

    async def _waiting(self) -> None:
        s = self._s
        scan: ScanResult | None = await self._read(api.SCAN_MASTER)
        if scan is None:
            return
        presence = self._presence(scan)
        if presence == _Presence.GONE:
            await self._gone()
            return
        if presence == _Presence.PRESENT:
            result = await self._check()
            if result is None:
                return
            if result.verdict == Verdict.MET:
                s.phase = Phase.PREPARE
                return
            if result.verdict == Verdict.NEEDS_HUMAN:
                await self._park(ParkReason.CONDITION_NEEDS_HUMAN)
                return
        poll = int(workflow.now().timestamp() // timing.POLL_INTERVAL.total_seconds())
        await workflow.sleep(timing.POLL_INTERVAL + poll_jitter(s.key, poll))

    async def _prepare(self) -> None:
        s = self._s
        found: Record | None = await self._read(api.FIND_RECORD_FOR_KEY, s.key)
        if found is None:
            return
        # Re-derive: everything but the session count, the gone marker and
        # the generic backoff comes from GitHub (M-31, N04).
        s = self._s = WfuState(
            s.key,
            phase=Phase.PREPARE,
            sessions_used=s.sessions_used,
            gone_seen_on=s.gone_seen_on,
            read_backoff_step=s.read_backoff_step,
        )
        # A record a closing phase rewrote belongs to an earlier, finished
        # wait (the key may have been removed and added again).
        record = found.record
        if record is not None and record.phase in _CLOSING:
            record = None
        if record is not None:
            s.attempt = record.attempts_counted
            s.sessions_used = max(s.sessions_used, record.sessions_used)
            s.record_written = True
        pr = found.pr
        human = found.branch is not None and not found.branch.bot_only
        if pr is not None and (pr.status != PrStatus.OPEN or human):
            # DONE, REJECTED or HUMAN_TOOK_OVER, with no write: never held.
            await self._adopt_pr(found, pr, record)
            return
        if pr is not None:
            # Before the hold, so that HELD's checks know the PR.
            s.pr = pr.number
        # After the re-derive, so a HELD record carries GitHub's counts; a
        # park's record is never replaced by one.
        parked = record is not None and record.phase == Phase.NEEDS_HUMAN
        if not parked and await self._hold():
            return
        if record is not None and record.phase == Phase.HELD:
            # The hold is over (a release that could not rewrite the record,
            # or a run that ended while held): the record must not say held.
            s.pending_record = self._record(Phase.PREPARE, uncounted=False)
            reason = s.park_reason
            if not await self._retry_record():
                return
            # Not a park: an unavailable tracking issue leaves the rewrite
            # pending, and no park reason.
            s.park_reason = reason
        if pr is not None:
            await self._adopt_pr(found, pr, record)
            return
        if record is not None and record.phase == Phase.NEEDS_HUMAN:
            s.park_reason = record.park_reason
            s.phase = Phase.NEEDS_HUMAN
            return
        if found.branch is not None and found.branch.bot_only:
            s.base_sha = found.branch.base_sha
            s.last_pushed_sha = found.branch.head_sha
            s.attempt = max(s.attempt, 1)
            s.wait_ci_started_at = s.condition_checked_at = workflow.now()
            opened = await self._open_pr(False, None)
            if opened is not None:
                s.phase = Phase.WAIT_CI
                await self._pr_created(opened)
            return
        scan: ScanResult | None = await self._read(api.SCAN_MASTER)
        if scan is None:
            return
        presence = self._presence(scan)
        if presence != _Presence.PRESENT:
            s.phase = Phase.WAITING
            return
        if any(policy.is_denied(site.path) for site in scan.sites_of(s.key) or []):
            await self._park(ParkReason.DENIED_PATH)
            return
        result = await self._check()
        if result is None:
            return
        if result.verdict == Verdict.PENDING:
            s.phase = Phase.WAITING
        elif result.verdict == Verdict.NEEDS_HUMAN:
            await self._park(ParkReason.CONDITION_NEEDS_HUMAN)
        elif s.attempt >= timing.MAX_ATTEMPTS:
            s.base_sha = scan.master_sha
            s.phase = Phase.FINAL
        else:
            s.base_sha = scan.master_sha
            s.attempt += 1
            s.phase = Phase.EDIT

    async def _adopt_pr(
        self, found: Record, pr: PrInfo, record: RecordComment | None
    ) -> None:
        """Adopt the key's PR; attempts and sessions are the larger of the
        marker log's and the record's."""
        s = self._s
        if pr.status == PrStatus.MERGED:
            s.phase = Phase.DONE
            return
        if pr.status == PrStatus.CLOSED:
            s.phase = Phase.REJECTED
            return
        if found.branch is not None and not found.branch.bot_only:
            s.pr = pr.number
            s.phase = Phase.HUMAN_TOOK_OVER
            return
        s.pr = pr.number
        s.last_pushed_sha = pr.head_sha
        log = found.log
        if log is not None:
            s.attempt = max(s.attempt, log.attempts)
            s.base_sha = log.base_sha
            s.sessions_used = max(s.sessions_used, log.sessions_used)
            s.wait_ci_started_at = log.wait_ci_started_at
            s.await_review_started_at = log.await_review_started_at
        elif found.branch is not None:
            s.base_sha = found.branch.base_sha
        s.attempt = max(s.attempt, 1)
        if record is not None and record.phase == Phase.NEEDS_HUMAN:
            # Parked with its PR, draft or since marked ready: the parked
            # loop's ready → watch edge applies from here, unless the park's
            # own draft conversion never succeeded.
            s.park_reason = record.park_reason
            s.draft_pending = record.note == RecordNote.DRAFT_FAILED and not pr.draft
            s.phase = Phase.NEEDS_HUMAN
            return
        if pr.draft:
            # A bot PR is a draft only when it was parked (FINAL opens drafts,
            # parks convert to draft), even when its record is missing.
            reason = (log.park_reason if log else None) or ParkReason.ADOPTED_DRAFT
            await self._park(reason, draft=False, comment=False)
            return
        if s.base_sha is None:
            # No marker and no branch: nothing to rebuild an attempt on.
            await self._park(ParkReason.PATCH_DOES_NOT_APPLY)
            return
        ci = await self._read(api.CI_STATUS, s.key, pr.head_sha)
        if ci is None:
            return
        now = workflow.now()
        if ci.state == CiState.GREEN:
            s.phase = Phase.AWAIT_REVIEW
            if s.await_review_started_at is None:
                s.await_review_started_at = now
                await self._update_marker(s.attempt)
        elif ci.state == CiState.RED:
            s.ci_run = ci.run_id
            self._counted()
        else:
            s.wait_ci_started_at = s.wait_ci_started_at or now
            s.phase = Phase.WAIT_CI

    async def _edit(self) -> None:
        s = self._s
        if s.sessions_used >= timing.MAX_SESSIONS:
            await self._park(ParkReason.SESSIONS_EXHAUSTED)
            return
        if s.pending_reset_at is not None:
            now = workflow.now()
            if now < s.pending_reset_at:
                await workflow.sleep(s.pending_reset_at - now)
            s.pending_reset_at = None
        if s.pr is not None and not await self._pr_gate():
            return
        scan: ScanResult | None = await self._read(api.SCAN_MASTER)
        if scan is None:
            return
        presence = self._presence(scan)
        if presence == _Presence.GONE:
            await self._gone()
            return
        if presence == _Presence.ABSENT_ONCE:
            self._uncounted_to_waiting()
            return
        if s.base_sha is None:
            # A carried state without a base: re-derive (N04).
            s.phase = Phase.PREPARE
            return
        if await self._hold():
            return
        job_id = str(workflow.uuid4())
        commit_ts = workflow.now()
        request = ClaudeEditRequest(
            s.key, s.attempt, job_id, s.base_sha, s.fresh_base, s.ci_run, s.lint_facts
        )
        try:
            outcome = await self._run(api.CLAUDE_EDIT, request)
        except ActivityError as err:
            kind = _error_type(err)
            s.sessions_used += _sessions_started(err)
            if kind == errors.CLAUDE_USAGE_LIMIT:
                limit = _details(err, UsageLimitDetails)
                reset_at = limit.reset_at if limit is not None else None
                now = workflow.now()
                wait = (
                    timing.USAGE_LIMIT_FALLBACK
                    if reset_at is None
                    else min(
                        max(
                            reset_at + timing.USAGE_LIMIT_MARGIN - now,
                            timing.USAGE_LIMIT_MIN,
                        ),
                        timing.USAGE_LIMIT_MAX,
                    )
                )
                s.pending_reset_at = now + wait
            elif kind in (errors.CLAUDE_NO_CHANGE, errors.CLAUDE_BUDGET_EXCEEDED):
                await self._count_failure("no_change", job_id)
            elif kind in (errors.CLAUDE_AUTH_FAILED, errors.CLAUDE_BILLING):
                await self._auth_claude()
            elif kind == errors.GITHUB_AUTH_FAILED:
                self._auth_github()
            elif kind == errors.HELD_BEFORE_EDIT:
                self._enter_hold()
            elif kind == errors.POLICY_VIOLATION:
                await self._park(ParkReason.POLICY_VIOLATION)
            elif kind == errors.PATCH_DOES_NOT_APPLY:
                await self._park(ParkReason.PATCH_DOES_NOT_APPLY)
            elif kind == errors.LEASE_REJECTED:
                s.phase = Phase.HUMAN_TOOK_OVER
            elif kind == errors.REF_NOT_FOUND:
                await self._park(ParkReason.REF_NOT_FOUND)
            elif kind == errors.INVALID_REQUEST:
                # The carried state no longer makes a valid request.
                s.phase = Phase.PREPARE
            elif kind == errors.CONDITION_NOT_MET:
                if s.pr is not None:
                    await self._park(ParkReason.CONDITION_FLAPPED)
                else:
                    self._uncounted_to_waiting()
            else:
                await self._backoff()
            return
        s.sessions_used += outcome.sessions_started
        if outcome.status == ClaudeStatus.CANNOT_REMOVE:
            await self._park(ParkReason.CANNOT_REMOVE)
            return
        s.pending_push = PushRequest(
            key=s.key,
            attempt=s.attempt,
            job_id=job_id,
            base_sha=s.base_sha,
            start_sha=outcome.start_sha,
            diff=outcome.diff,
            message=outcome.message,
            commit_ts=commit_ts,
            expected_remote=s.last_pushed_sha,
            notes=attempt_notes(outcome.summary, outcome.risk_notes),
        )
        s.lint_facts = None
        s.ci_run = None
        s.phase = Phase.PUSH

    async def _push(self) -> None:
        s = self._s
        request = s.pending_push
        if request is None:
            s.phase = Phase.PREPARE
            return
        # The post-EDIT pr_state (P15, P16) runs here, not in EDIT, so that a
        # failed or auth-failed read keeps pending_push and the next PUSH
        # iteration retries the same push instead of running Claude again.
        if s.pr is not None and not await self._pr_gate():
            if s.phase in (Phase.DONE, Phase.REJECTED, Phase.HUMAN_TOOK_OVER):
                s.pending_push = None
            return
        if await self._hold():
            return
        try:
            result = await self._run(api.PUSH_BRANCH, request)
        except ActivityError as err:
            await self._push_failed(err, request)
            return
        self._pushed(result.head)
        created = s.pr is None
        opened = await self._open_pr(False, request.job_id, request.notes)
        if opened is not None:
            s.pending_push = None
            s.phase = Phase.WAIT_CI
            if created:
                await self._pr_created(opened)

    async def _push_failed(self, err: ActivityError, request: PushRequest) -> None:
        """push_branch's errors, for PUSH and FINAL alike (design §3.2)."""
        s = self._s
        kind = _error_type(err)
        if kind == errors.GITHUB_AUTH_FAILED:
            self._auth_github()
            return
        if kind == errors.HELD_BEFORE_EDIT:
            self._enter_hold()
            return
        s.pending_push = None
        if kind == errors.KEY_GONE:
            if request.final:
                s.phase = Phase.WAITING
                return
            # KeyGone means a site at base_sha left master. If the key is
            # still there (a multi-site tag partly removed), the same attempt
            # restarts on master's tip; else WAITING (the 2-scan rule).
            scan: ScanResult | None = await self._read(api.SCAN_MASTER)
            if scan is None:
                return
            if scan.sites_of(s.key) is not None:
                s.base_sha = scan.master_sha
                s.fresh_base = True
                s.phase = Phase.EDIT
            else:
                self._uncounted_to_waiting()
        elif kind == errors.CONDITION_NOT_MET:
            if request.final:
                # The final patch may have landed (a lost completion): as at
                # FINAL's PR open, park rather than let adoption reopen it.
                await self._park(
                    ParkReason.CONDITION_FLAPPED, note=RecordNote.FINAL_PUSHED
                )
            elif s.pr is not None:
                await self._park(ParkReason.CONDITION_FLAPPED)
            else:
                self._uncounted_to_waiting()
        elif kind == errors.PR_CLOSED:
            self._closed(err)
        elif kind == errors.POLICY_VIOLATION:
            await self._park(ParkReason.POLICY_VIOLATION)
        elif kind == errors.PATCH_DOES_NOT_APPLY:
            await self._park(ParkReason.PATCH_DOES_NOT_APPLY)
        elif kind == errors.LEASE_REJECTED:
            s.phase = Phase.HUMAN_TOOK_OVER
        elif kind == errors.LOCAL_LINT_FAILED and not request.final:
            lint = _details(err, LintDetails)
            s.lint_facts = lint.facts if lint is not None else None
            s.last_pushable = (
                LastPushable(
                    request.job_id,
                    request.start_sha,
                    request.diff,
                    request.message,
                    request.notes,
                )
                if request.diff.count("\n") <= timing.LAST_PUSHABLE_MAX_LINES
                else None
            )
            await self._count_failure("lint_failed", request.job_id, request.notes)
        else:
            await self._park(ParkReason.SIDE_EFFECT_FAILED)

    async def _final(self) -> None:
        s = self._s
        if await self._hold():
            return
        if s.pr is not None:
            if await self._pr_gate():
                await self._park(ParkReason.ATTEMPTS_EXHAUSTED)
            return
        if s.base_sha is None:
            s.phase = Phase.PREPARE
            return
        pushable = s.last_pushable
        if (
            s.pending_push is None
            and pushable is not None
            and pushable.start_sha == (s.last_pushed_sha or s.base_sha)
        ):
            s.pending_push = PushRequest(
                key=s.key,
                attempt=s.attempt,
                job_id=pushable.job_id,
                base_sha=s.base_sha,
                start_sha=pushable.start_sha,
                diff=pushable.diff,
                message=pushable.message,
                notes=pushable.notes,
                commit_ts=workflow.now(),
                expected_remote=s.last_pushed_sha,
                final=True,
            )
        request = s.pending_push
        if request is None or not request.final:
            s.pending_push = None
            await self._park(ParkReason.ATTEMPTS_EXHAUSTED)
            return
        try:
            result = await self._run(api.PUSH_BRANCH, request)
        except ActivityError as err:
            await self._push_failed(err, request)
            return
        self._pushed(result.head)
        opened = await self._open_pr(True, request.job_id, request.notes)
        if opened is None:
            return
        s.pr = opened.number
        s.pending_push = None
        await self._park(
            ParkReason.ATTEMPTS_EXHAUSTED, draft=False, facts=result.lint_facts
        )

    async def _wait_ci(self) -> None:
        s = self._s
        now = workflow.now()
        if s.wait_ci_started_at is None:
            s.wait_ci_started_at = now
        started = s.wait_ci_started_at
        while started + ci_poll_offset(s.ci_poll_step) < now:
            s.ci_poll_step += 1
        await workflow.sleep(started + ci_poll_offset(s.ci_poll_step) - now)
        s.ci_poll_step += 1
        if not await self._pr_gate() or not await self._recheck():
            return
        if s.last_pushed_sha is None:
            s.phase = Phase.PREPARE
            return
        ci = await self._read(api.CI_STATUS, s.key, s.last_pushed_sha)
        if ci is None:
            return
        now = workflow.now()
        if ci.state == CiState.GREEN:
            s.ci_run = None
            s.await_review_started_at = now
            s.phase = Phase.AWAIT_REVIEW
            await self._update_marker(s.attempt)
            return
        if ci.state == CiState.RED:
            # A run without an id is never "seen before": no re-poll can
            # confirm it, so it is polled until it changes or the ceiling.
            if ci.run_id is None or s.ci_run != ci.run_id:
                s.ci_run = ci.run_id
            elif s.attempt >= timing.MAX_ATTEMPTS:
                s.phase = Phase.FINAL
                return
            elif (ci.behind_by or 0) > timing.FRESH_BASE_AFTER:
                await self._fresh_base()
                return
            else:
                self._counted()
                return
        elif ci.state == CiState.CONFLICT:
            if s.attempt >= timing.MAX_ATTEMPTS:
                s.phase = Phase.FINAL
            else:
                await self._fresh_base()
            return
        elif ci.state == CiState.INFRA and not s.infra_notice_sent:
            if not await self._notice(
                CommentKind.INFRA_RERUN, f"infra:{s.last_pushed_sha}"
            ):
                return
            s.infra_notice_sent = True
        elif ci.state == CiState.ABNORMAL:
            await self._park(ParkReason.CI_ABNORMAL)
            return
        elif ci.state == CiState.NO_RUN and now - started >= timing.CI_NO_RUN_AFTER:
            await self._park(ParkReason.CI_NO_RUN)
            return
        if now - started >= timing.CI_CEILING:
            await self._park(ParkReason.CI_CEILING)

    async def _await_review(self) -> None:
        s = self._s
        if not await self._pr_gate():
            return
        if not s.watch_only:
            scan: ScanResult | None = await self._read(api.SCAN_MASTER)
            if scan is None:
                return
            if self._presence(scan) == _Presence.GONE:
                await self._gone()
                return
            if not await self._recheck():
                return
        now = workflow.now()
        started = s.await_review_started_at or now
        s.await_review_started_at = started
        fast = now < started + timing.AWAIT_REVIEW_FAST_FOR
        await workflow.sleep(
            timing.AWAIT_REVIEW_POLL if fast else timing.AWAIT_REVIEW_SLOW_POLL
        )

    async def _parked(self) -> None:
        s = self._s
        phase = s.phase
        await workflow.sleep(timing.PARKED_POLL)
        pr_open = False
        if s.pr is not None:
            state = await self._read(api.PR_STATE, s.key)
            if state is None:
                return
            if state.pr is not None:
                status = state.pr.status
                pr_open = status == PrStatus.OPEN
                if status == PrStatus.MERGED:
                    s.phase = Phase.DONE
                elif status == PrStatus.CLOSED and s.phase != Phase.REJECTED:
                    s.phase = Phase.REJECTED
                elif pr_open and (
                    s.phase == Phase.REJECTED
                    or (
                        s.phase == Phase.NEEDS_HUMAN
                        and not state.pr.draft
                        # The only NEEDS_HUMAN park that leaves its PR ready,
                        # and a park whose draft conversion is still pending;
                        # every other one converted it to draft, so a ready
                        # PR means the user's decision.
                        and s.park_reason != ParkReason.KEY_GONE_PR_OPEN
                        and not s.draft_pending
                    )
                ):
                    s.watch_only = True
                    s.phase = Phase.AWAIT_REVIEW
                if s.phase != phase:
                    return
                if s.draft_pending and pr_open:
                    try:
                        await self._run(api.CONVERT_TO_DRAFT, s.key)
                    except ActivityError as err:
                        if _error_type(err) == errors.GITHUB_AUTH_FAILED:
                            self._auth_github()
                            return
                    else:
                        s.draft_pending = False
                        # The record no longer says the draft failed.
                        s.record_written = False
                        s.pending_record = self._record(
                            Phase.NEEDS_HUMAN, uncounted=False
                        )
            if s.pending_notice is not None and not pr_open:
                # A PR-bound notice for a PR that is no longer open.
                s.pending_notice = None
        if not await self._flush_notice():
            self._auth_github()
            return
        # Before the scan: a gone key with an open PR returns from it at
        # every poll.
        if s.phase == Phase.NEEDS_HUMAN and not s.record_written:
            if s.pending_record is None:
                s.pending_record = self._record(Phase.NEEDS_HUMAN, uncounted=False)
            if not await self._retry_record():
                return
        scan: ScanResult | None = await self._read(api.SCAN_MASTER)
        if scan is None:
            return
        if self._presence(scan) == _Presence.GONE:
            if not pr_open:
                s.phase = Phase.GONE
            elif not s.gone_notice_sent and await self._notice(
                CommentKind.KEY_GONE, f"key_gone:{s.pr}"
            ):
                s.gone_notice_sent = True
            return
        if (
            s.phase == Phase.NEEDS_HUMAN
            and s.record_written
            and s.pr is None
            and s.park_reason != ParkReason.TRACKING_ISSUE_UNAVAILABLE
        ):
            found: Record | None = await self._read(api.FIND_RECORD_FOR_KEY, s.key)
            if found is not None and found.record is None and found.pr is None:
                # The owner deleted the record: retry from scratch (M-29).
                s.attempt = s.sessions_used = 0
                s.park_reason = None
                s.phase = Phase.PREPARE

    async def _held(self) -> None:
        """Re-read the hold switch every HOLD_POLL; release goes back to PUSH
        or FINAL, from any other phase to PREPARE.
        Meanwhile WAITING's checks run at its cadence: the gone rule, and a
        condition no longer met (WAITING, or with a PR the park of a flapped
        re-check). A failed or NEEDS_HUMAN check parks exactly as in WAITING;
        that park is not a hold, and releasing the switch does not undo it."""
        s = self._s
        if not await self._retry_record():
            return
        await workflow.sleep(timing.HOLD_POLL)
        held = await self._read(api.HOLD_BEFORE_EDIT)
        if held is None:
            return
        if not held:
            await self._leave_hold(
                s.held_from
                if s.held_from in (Phase.PUSH, Phase.FINAL)
                else Phase.PREPARE
            )
            return
        now = workflow.now()
        checked = s.condition_checked_at
        if checked is not None and now - checked < timing.POLL_INTERVAL:
            return
        scan: ScanResult | None = await self._read(api.SCAN_MASTER)
        if scan is None:
            return
        s.condition_checked_at = now
        presence = self._presence(scan)
        if presence == _Presence.GONE:
            # Not a hold any more: a closing record or a park sets its own.
            s.park_reason = None
            await self._gone()
            if Phase.HELD in (s.phase, s.auth_return_phase):
                s.park_reason = ParkReason.HELD_BEFORE_EDIT
            return
        if presence == _Presence.ABSENT_ONCE:
            return
        result = await self._check()
        if result is None or result.verdict == Verdict.MET:
            return
        if result.verdict == Verdict.PENDING and s.pr is None:
            await self._leave_hold(Phase.WAITING)
        else:
            await self._park(
                ParkReason.CONDITION_FLAPPED
                if result.verdict == Verdict.PENDING
                else ParkReason.CONDITION_NEEDS_HUMAN
            )

    async def _auth_parked_github(self) -> None:
        s = self._s
        await workflow.sleep(timing.GITHUB_AUTH_PROBE)
        try:
            await self._run(api.PROBE_GITHUB)
        except ActivityError:
            return
        s.phase = s.auth_return_phase or Phase.WAITING
        s.auth_return_phase = None

    async def _auth_parked_claude(self) -> None:
        s = self._s
        await workflow.sleep(timing.CLAUDE_AUTH_RETRY)
        if s.pending_notice is not None:
            if s.pr is not None:
                state = await self._read(api.PR_STATE, s.key)
                if state is None:
                    return
                if state.pr is None or state.pr.status != PrStatus.OPEN:
                    s.pending_notice = None
            if not await self._flush_notice():
                self._auth_github()
                return
        s.phase = s.auth_return_phase or Phase.EDIT
        s.auth_return_phase = None
        s.park_reason = None


@workflow.defn(name=api.RECONCILE)
class Reconcile:
    """scan_master → ensure_wait_workflows → render_tracking_issue (design
    §3.1). Each step is retried by its own policy; a failed step is logged
    and does not undo or skip the steps that do not depend on it."""

    @workflow.run
    async def run(self) -> None:
        scan: ScanResult | None = None
        try:
            scan = await workflow.execute_activity(
                api.scan_master, **api.activity_options(api.SCAN_MASTER)
            )
        except ActivityError:
            workflow.logger.warning("scan_master failed")
        if scan is not None:
            try:
                await workflow.execute_activity(
                    api.ensure_wait_workflows,
                    [tag.key for tag in scan.tags],
                    **api.activity_options(api.ENSURE_WAIT_WORKFLOWS),
                )
            except ActivityError:
                workflow.logger.warning("ensure_wait_workflows failed")
        try:
            await workflow.execute_activity(
                api.render_tracking_issue,
                **api.activity_options(api.RENDER_TRACKING_ISSUE),
            )
        except ActivityError:
            workflow.logger.warning("render_tracking_issue failed")
