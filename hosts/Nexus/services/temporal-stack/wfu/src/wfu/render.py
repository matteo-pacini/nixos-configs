"""Python-rendered GitHub text (design §7): PR title and body, the PR
marker comment with the attempt log, the record comment, notices and the
tracking-issue table.

Refs are always in backticks, so commits.sh's closing-keyword check and
GitHub's autolinking never see them. Text written by Claude is quoted one
line per code span with ``@`` and URLs neutralised. Machine-read state sits
in HTML comments as JSON; only bot-authored comments are ever parsed.
"""

import json
import re
import unicodedata
from typing import Any

from temporalio.converter import AdvancedJSONEncoder, value_to_type

from wfu.models import (
    AttemptLog,
    CiFacts,
    CommentKind,
    ConditionResult,
    ParkReason,
    Phase,
    RecordComment,
    TagKey,
    TagSite,
    Verdict,
)

DEPLOY_NOTE = "Merging deploys to hosts via the deploy branch."
MAX_QUOTED = 4000
MAX_NOTES = 1000
_CONTROL = re.compile(
    r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07|[\x00-\x08\x0b-\x1f\x7f]"
)
BIDI = re.compile("[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]")


def neutralise(text: str) -> str:
    """Claude's free text made inert for GitHub: escapes and control and
    bidi characters dropped, backticks removed, ``@`` → ``(at)``, ``://`` →
    ``[:]//``, ``www.`` → ``www[.]``, HTML comment delimiters broken up,
    capped at MAX_QUOTED characters."""
    text = BIDI.sub("", _CONTROL.sub("", unicodedata.normalize("NFKC", text)))
    text = text.replace("`", "'").replace("@", "(at)").replace("://", "[:]//")
    text = text.replace("<!--", "<!- -").replace("-->", "- ->")
    return re.sub(r"(?i)www\.", "www[.]", text)[:MAX_QUOTED]


def quote(text: str) -> str:
    """``neutralise``d text as a Markdown quote, each line a code span."""
    return "\n".join(
        f"> `{line}`" if line.strip() else ">" for line in neutralise(text).splitlines()
    )


def _code(s: str | None) -> str:
    return f"`{(s or '?').replace('`', '')}`"


def evidence_sentence(key: TagKey, result: ConditionResult) -> str:
    """One sentence stating what the check saw, from restricted fields and
    the canonical ref only."""
    e = result.evidence
    ref = _code(key.ref)
    if result.verdict != Verdict.MET:
        return f"The {key.condition} condition on {ref} is {result.verdict} ({_code(result.reason)})."
    match key.condition:
        case "merged":
            return f"Upstream {ref} is merged" + (
                f" as {_code(e.merge_sha)}." if e.merge_sha else "."
            )
        case "closed":
            reason = f" ({_code(e.state_reason)})" if e.state_reason else ""
            return f"Upstream {ref} is closed{reason}."
        case "unstable":
            return f"Commit {_code(e.merge_sha)} of {ref} is in the locked nixpkgs {_code(e.lock.nixpkgs[:12])}."
        case "green":
            return f"The latest finished Hydra build of {ref} has build status {_code(str(e.build_status))}."
        case _:
            return (
                f"{_code(key.ref.split('>=')[0])} is {_code(e.version_locked)} in the locked nixpkgs and "
                f"{_code(e.version_master)} in the locked nixpkgs-master, wanted at least {_code(e.version_wanted)}."
            )


def pr_title(key: TagKey) -> str:
    return f"chore(wait-for): drop a workaround, {key.condition} condition met"


def pr_marker(key: TagKey) -> str:
    return f"<!-- wfu:pr {key.h16} -->"


def pr_body(
    key: TagKey, sites: list[TagSite], result: ConditionResult, message: str
) -> str:
    """The PR description. ``message`` is the head commit's message; its
    body (after the subject) is quoted as Claude's account."""
    lines = [evidence_sentence(key, result), "", "Tag sites removed:"]
    lines += [f"- {_code(f'{s.path}:{s.line}')}" for s in sites]
    detail = message.split("\n", 1)[1].strip() if "\n" in message else ""
    if detail:
        lines += [
            "",
            "The edit, as described by its author (Claude):",
            "",
            quote(detail),
        ]
    lines += ["", DEPLOY_NOTE, "", pr_marker(key)]
    return "\n".join(lines) + "\n"


def _payload(obj: Any) -> str:
    # Escaping < and > keeps "<!--" and "-->" out of the HTML comment.
    text = json.dumps(obj, cls=AdvancedJSONEncoder, sort_keys=True)
    return text.replace("<", "\\u003c").replace(">", "\\u003e")


def _find(tag: str, h16: str, body: str) -> Any:
    """The JSON of the machine block, which the bot always writes as the
    comment's last line; anything above it (quoted text included) is never
    read. None when that line is not such a block or does not parse."""
    last = body.rstrip().rsplit("\n", 1)[-1]
    m = re.fullmatch(rf"<!-- wfu:{tag} {h16} (.*) -->", last)
    if not m:
        return None
    try:
        return json.loads(m[1])
    except ValueError:
        return None


def log_header(key: TagKey) -> str:
    """How every PR marker comment of ``key`` starts."""
    return f"Removal attempts for {_code(key.key)}: "


def log_comment(key: TagKey, log: AttemptLog) -> str:
    """The PR marker comment. Each entry's notes (Claude's text) are quoted
    with ``quote``, at most MAX_NOTES characters."""
    lines = [
        f"{log_header(key)}{log.attempts}, Claude sessions: {log.sessions_used}, base {_code(log.base_sha[:12])}.",
    ]
    if log.park_reason:
        lines.append(f"Parked for a human: {_code(log.park_reason)}.")
    for e in log.entries:
        lines.append(
            f"- attempt {e.attempt}: {_code(e.result)}"
            + (f" at {_code(e.head_sha[:12])}" if e.head_sha else "")
        )
        if e.notes.strip():
            lines += ["", quote(e.notes[:MAX_NOTES]), ""]
    lines += ["", f"<!-- wfu:log {key.h16} {_payload(log)} -->"]
    return "\n".join(lines) + "\n"


def parse_log(key: TagKey, body: str) -> AttemptLog | None:
    data = _find("log", key.h16, body)
    if data is None:
        return None
    try:
        return value_to_type(AttemptLog, data)
    except (TypeError, ValueError, KeyError):
        return None


def log_marker(key: TagKey) -> str:
    return f"<!-- wfu:log {key.h16} "


def record_marker(key: TagKey) -> str:
    return f"<!-- wfu:record {key.h16} "


def record_comment(
    key: TagKey, record: RecordComment | None, notices: list[dict[str, Any]]
) -> str:
    """The key's record comment on the tracking issue: the record and the
    notices addressed to it (``{"id", "kind", "park_reason"}``)."""
    held = record is not None and record.phase == Phase.HELD
    lines = [f"Record for {_code(key.key)}"]
    if record:
        lines[0] += (
            f": {_code(record.phase)}, attempts {record.attempts_counted}, sessions {record.sessions_used}"
            + (
                f", parked: {_code(record.park_reason)}"
                if record.park_reason and not held
                else ""
            )
            + (f", note: {_code(record.note)}" if record.note else "")
        )
    lines[0] += "."
    lines += [
        f"- {notice_text(CommentKind(n['kind']), n.get('park_reason'))}"
        for n in notices
    ]
    lines += [
        "",
        "Held: no Claude edit, push or PR write until the hold switch is off."
        if held
        else "Delete this comment to make the bot retry the key.",
        "",
    ]
    lines.append(
        f"<!-- wfu:record {key.h16} {_payload({'record': record, 'notices': notices})} -->"
    )
    return "\n".join(lines) + "\n"


def parse_record(
    key: TagKey, body: str
) -> tuple[RecordComment | None, list[dict[str, Any]]] | None:
    """None when ``body`` is not the key's record comment."""
    data = _find("record", key.h16, body)
    if not isinstance(data, dict):
        return None
    try:
        record = (
            value_to_type(RecordComment, data["record"]) if data.get("record") else None
        )
    except (TypeError, ValueError, KeyError):
        return None
    return record, data.get("notices", [])


def parse_any_record(body: str) -> RecordComment | None:
    m = re.fullmatch(
        r"<!-- wfu:record ([0-9a-f]{16}) .* -->", body.rstrip().rsplit("\n", 1)[-1]
    )
    if not m:
        return None
    data = _find("record", m[1], body)
    if not isinstance(data, dict) or not data.get("record"):
        return None
    try:
        record = value_to_type(RecordComment, data["record"])
    except (TypeError, ValueError, KeyError):
        return None
    return record if record.key.h16 == m[1] else None


_NOTICES = {
    CommentKind.PARKED: "The bot parked this key for a human.",
    CommentKind.INFRA_RERUN: "The last CI run failed in an infrastructure step; please re-run it.",
    CommentKind.KEY_GONE: "The tag is no longer on master; this PR is left for you to merge or close.",
    CommentKind.CLAUDE_AUTH: "Claude's credentials were refused; the bot retries every 12 hours.",
}


def notice_text(kind: CommentKind, park_reason: ParkReason | str | None) -> str:
    return _NOTICES[kind] + (f" Reason: {_code(park_reason)}." if park_reason else "")


def notice_marker(key: TagKey, notice_id: str) -> str:
    return f"<!-- wfu:notice {key.h16} {re.sub(r'[^A-Za-z0-9_.:-]', '', notice_id)} -->"


def notice_comment(
    key: TagKey,
    kind: CommentKind,
    notice_id: str,
    park_reason: ParkReason | None,
    facts: CiFacts | None,
) -> str:
    lines = [notice_text(kind, park_reason)]
    if facts:
        lines += [
            f"- {_code(f.job)} / {_code(f.step)}: {_code(f.error_class)}"
            + (f" at {_code(f.location)}" if f.location else "")
            for f in facts.failures
        ]
        lines += [
            f"- {_code(f.tool)}: {_code(f.message)}"
            + (f" at {_code(f.location)}" if f.location else "")
            for f in facts.lint
        ]
    lines += ["", notice_marker(key, notice_id)]
    return "\n".join(lines) + "\n"


TABLE_MARKER = "<!-- wfu:table -->"


def tracking_table(records: list[RecordComment]) -> str:
    """The tracking issue body: a table derived from the record comments."""
    lines = [
        "Keys the WaitForUpstream bot has recorded. Derived from the record comments below; edits here are overwritten.",
        "",
        "| key | phase | attempts | sessions | park reason |",
        "|---|---|---|---|---|",
    ]
    for r in sorted(records, key=lambda r: r.key.key):
        lines.append(
            f"| {_code(r.key.key).replace('|', '\\|')} | {_code(r.phase)} | {r.attempts_counted} | {r.sessions_used} | "
            f"{_code(r.park_reason) if r.park_reason else ''} |"
        )
    lines += ["", TABLE_MARKER]
    return "\n".join(lines) + "\n"
