"""What GitHub holds for a key (design §3.1), read from bot-authored
content only: the key's bot PR, its marker comment's attempt log, and the
key's record comment on the tracking issue ``#$WFU_TRACKING_ISSUE``."""

import asyncio
import os
from collections import defaultdict
from dataclasses import replace
from typing import Any

from temporalio.exceptions import ApplicationError

from wfu import errors, github, render
from wfu.models import AttemptLog, Phase, PrInfo, PrStatus, RecordComment, TagKey

_key_locks: defaultdict[str, asyncio.Lock] = defaultdict(asyncio.Lock)
# Without it, a render that read the comments before another key's record
# was written could PATCH after that key's own render and drop its row.
_render_lock = asyncio.Lock()


def key_lock(key: TagKey) -> asyncio.Lock:
    """Serialises this process's writes to one key's comments."""
    return _key_locks[key.h16]


def tracking_issue() -> int:
    return int(os.environ["WFU_TRACKING_ISSUE"])


def pr_info(pr: dict[str, Any]) -> PrInfo:
    if pr.get("merged") or pr.get("merged_at"):
        status = PrStatus.MERGED
    elif pr["state"] == "closed":
        status = PrStatus.CLOSED
    else:
        status = PrStatus.OPEN
    return PrInfo(pr["number"], status, bool(pr.get("draft")), pr["head"]["sha"])


async def latest_pr(
    key: TagKey, permissions: dict[str, str] = github.PULLS_READ
) -> dict[str, Any] | None:
    """The newest bot-authored PR whose head is the key's branch, any state."""
    prs = await github.paginate(
        f"/repos/{github.repo()}/pulls?state=all&head={github.owner()}:{key.branch}",
        permissions,
    )
    ours = [
        p
        for p in prs
        if github.is_bot_user(p.get("user")) and p["head"]["ref"] == key.branch
    ]
    return max(ours, key=lambda p: p["number"], default=None)


async def bot_comments(issue: int, permissions: dict[str, str]) -> list[dict[str, Any]]:
    comments = await github.paginate(
        f"/repos/{github.repo()}/issues/{issue}/comments", permissions
    )
    return [c for c in comments if github.is_bot_content(c)]


async def pr_log(
    key: TagKey, pr: int, permissions: dict[str, str] = github.PULLS_READ
) -> tuple[int, AttemptLog] | None:
    """The PR marker comment's id and attempt log. Only a comment that
    starts as a marker comment counts: a notice quoting facts may contain
    marker text."""
    for c in await bot_comments(pr, permissions):
        if c["body"].startswith(render.log_header(key)) and (
            log := render.parse_log(key, c["body"])
        ):
            return c["id"], log
    return None


def merge_log(old: AttemptLog, new: AttemptLog) -> AttemptLog:
    """``new`` with ``old``'s entries kept: entries are merged by attempt
    number, ``new``'s winning, in attempt order."""
    by_attempt = {e.attempt: e for e in old.entries} | {
        e.attempt: e for e in new.entries
    }
    return replace(new, entries=sorted(by_attempt.values(), key=lambda e: e.attempt))


def unavailable(msg: str) -> ApplicationError:
    return ApplicationError(
        msg, type=errors.TRACKING_ISSUE_UNAVAILABLE, non_retryable=True
    )


async def check_tracking_issue(writable: bool = True) -> None:
    """Raise TrackingIssueUnavailable when the tracking issue is deleted or,
    with ``writable``, closed or locked."""
    resp = await github.api(
        "GET", f"/repos/{github.repo()}/issues/{tracking_issue()}", github.ISSUES_READ
    )
    if resp.status in (404, 410):
        raise unavailable("tracking issue deleted")
    issue = resp.check().json()
    if writable and (issue.get("state") != "open" or issue.get("locked")):
        raise unavailable("tracking issue closed or locked")


async def _write_refused(resp: github.Response) -> None:
    """Raise for a failed write to the tracking issue: unavailable when it
    is gone, or when a 403 comes from it being closed or locked; otherwise
    the generic error (a 403 may be a rate limit or a missing permission)."""
    if resp.status in (404, 410, 422):
        raise unavailable(f"tracking issue write refused: HTTP {resp.status}")
    if resp.status == 403:
        await check_tracking_issue()
    resp.check()


async def record_comment(
    key: TagKey,
) -> tuple[int, RecordComment | None, list[dict[str, Any]]] | None:
    """The key's record comment on the tracking issue: id, record, notices.
    Raises TrackingIssueUnavailable when the issue is deleted."""
    await check_tracking_issue(writable=False)
    for c in await bot_comments(tracking_issue(), github.ISSUES_READ):
        if render.record_marker(key) in c["body"] and (
            parsed := render.parse_record(key, c["body"])
        ):
            return c["id"], *parsed
    return None


async def put_record(
    key: TagKey,
    record: RecordComment | None = None,
    notice: dict[str, Any] | None = None,
) -> None:
    """Create or update the key's record comment: replace the record (when
    given) and append ``notice`` unless one with its id is there."""
    async with key_lock(key):
        await check_tracking_issue()
        found = await record_comment(key)
        old_record, notices = (found[1], found[2]) if found else (None, [])
        if notice and all(n.get("id") != notice["id"] for n in notices):
            notices = notices + [notice]
        body = render.record_comment(key, record or old_record, notices)
        path = f"/repos/{github.repo()}/issues"
        if found:
            resp = await github.api(
                "PATCH", f"{path}/comments/{found[0]}", github.ISSUES, {"body": body}
            )
        else:
            resp = await github.api(
                "POST",
                f"{path}/{tracking_issue()}/comments",
                github.ISSUES,
                {"body": body},
            )
        if not 200 <= resp.status < 300:
            await _write_refused(resp)


ENDED = (Phase.DONE, Phase.GONE, Phase.REJECTED, Phase.HUMAN_TOOK_OVER)
"""Phases in which a key is finished or in the owner's hands; the
tracking-issue table leaves their records out."""


async def render_tracking_issue() -> None:
    """Rewrite the tracking issue body as the table derived from the records
    not in an ENDED phase, PREPARE, WAITING, PUSH or FINAL, if it changed.
    Renders in this process run one at a time, so the last one includes
    every record written before it started."""
    async with _render_lock:
        await _render()


async def _render() -> None:
    await check_tracking_issue()
    records = [
        r
        for c in await bot_comments(tracking_issue(), github.ISSUES_READ)
        if (r := render.parse_any_record(c["body"]))
        and r.phase not in ENDED
        # Written only on leaving HELD, they say the key is no longer held.
        and r.phase not in (Phase.PREPARE, Phase.WAITING, Phase.PUSH, Phase.FINAL)
    ]
    body = render.tracking_table(records)
    path = f"/repos/{github.repo()}/issues/{tracking_issue()}"
    current = (await github.api("GET", path, github.ISSUES_READ)).check().json().get(
        "body"
    ) or ""
    if current != body:
        resp = await github.api("PATCH", path, github.ISSUES, {"body": body})
        if not 200 <= resp.status < 300:
            await _write_refused(resp)
