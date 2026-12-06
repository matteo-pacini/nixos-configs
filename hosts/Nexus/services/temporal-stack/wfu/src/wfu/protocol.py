"""Wire protocol between the claude_edit relay (uid wfu) and claude-runner
(uid claude) over one accepted connection of claude-runner.socket.

Relay → runner, in order:
  1. one ``RunnerRequest`` as a JSON line (UTF-8, ``\\n``-terminated,
     ≤ ``MAX_REQUEST_LINE`` bytes);
  2. an 8-byte big-endian unsigned length, then that many bytes of a git
     bundle (≤ ``MAX_BUNDLE``) holding ``start_sha`` and ``base_sha``.

Runner → relay: NDJSON, one object per line (≤ ``MAX_RESULT_LINE`` bytes),
each with a ``type`` field:
  - ``Progress`` every ``timing.RUNNER_HEARTBEAT`` until the end;
  - then exactly one ``Result`` or ``Failure``, after which the runner
    closes the connection.

EOF from the relay at any point ends the job: the runner kills the CLI's
process group. A connection the runner cannot serve (another job holds the
lock) gets a ``Failure`` with ``error_type`` ``RunnerBusy`` and 0 sessions.
``sessions_started`` on these lines counts this connection's sessions only;
the relay adds earlier attempts' (``RelayHeartbeat``). Lines are decoded into these dataclasses with
``temporalio.converter.value_to_type``; an unknown ``type``, a malformed
line or an early EOF is a ``RunnerFailed`` on the relay side.
"""

from dataclasses import dataclass
from datetime import datetime

from wfu.models import CiFacts, ClaudeStatus, TagKey, TagSite

VERSION = 1
MAX_REQUEST_LINE = 1 << 20
MAX_BUNDLE = 64 << 20
MAX_RESULT_LINE = 8 << 20
MAX_DIFF = 256 << 10
"""Limit on ``len(json.dumps(diff))`` (default ``ensure_ascii``, as Temporal's
converter encodes it); a longer diff is a PolicyViolation. Sized so that a
carried ``pending_push`` and ``last_pushable`` fit one continue-as-new input,
and a diff one activity result, under Temporal's 2 MiB payload limit."""
BUNDLE_LENGTH_BYTES = 8


@dataclass(frozen=True)
class RunnerRequest:
    """``evidence`` is the Python-rendered evidence sentence (restricted
    strings only). ``facts`` are already filtered. ``start_sha`` is checked
    out; ``base_sha`` is where AGENTS.md and the task rules are read."""

    version: int
    job_id: str
    attempt: int
    key: TagKey
    start_sha: str
    base_sha: str
    sites: list[TagSite]
    evidence: str
    facts: CiFacts | None = None


@dataclass(frozen=True)
class Progress:
    type: str
    """``"progress"``"""
    sessions_started: int


@dataclass(frozen=True)
class Result:
    """``diff`` is ``git diff --no-ext-diff --no-textconv`` against
    ``start_sha``; empty only with ``cannot_remove``."""

    type: str
    """``"result"``"""
    status: ClaudeStatus
    diff: str
    message: str
    summary: str
    risk_notes: str
    sessions_started: int


@dataclass(frozen=True)
class Failure:
    """``error_type`` is a ``wfu.errors`` constant (a Claude* type,
    ``RunnerBusy``, ``PolicyViolation`` or ``RunnerFailed``); the relay raises
    it as is. ``reset_at`` only with ``ClaudeUsageLimit``. ``detail`` is
    for logs, ``[ -~]{0,200}``."""

    type: str
    """``"failure"``"""
    error_type: str
    sessions_started: int
    reset_at: datetime | None = None
    detail: str = ""
