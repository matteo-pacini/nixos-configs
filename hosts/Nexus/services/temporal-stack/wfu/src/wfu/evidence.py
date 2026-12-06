"""The evidence cache (design §2.3): ``<state>/evidence/<h16>.json`` holds
the last check of a key against a lock. Only ``get`` writes it, with a
result from ``wfu.conditions``."""

import asyncio
import json
import os
from collections.abc import Awaitable
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import TypeVar

from temporalio import activity
from temporalio.converter import AdvancedJSONEncoder, value_to_type

from wfu import conditions
from wfu.models import Condition, ConditionResult, LockRevs, TagKey, Verdict

T = TypeVar("T")
HEARTBEAT_EVERY = 10.0


async def heartbeating(aw: Awaitable[T]) -> T:
    """Await ``aw``, heartbeating meanwhile when inside an activity.
    Cancelling the caller cancels ``aw``."""
    task = asyncio.ensure_future(aw)
    try:
        while True:
            done, _ = await asyncio.wait({task}, timeout=HEARTBEAT_EVERY)
            if done:
                return task.result()
            if activity.in_activity():
                activity.heartbeat()
    except asyncio.CancelledError:
        task.cancel()
        raise


def _path(key: TagKey) -> Path:
    return (
        Path(os.environ.get("WFU_STATE_DIR", "/var/lib/wfu"))
        / "evidence"
        / f"{key.h16}.json"
    )


def cached(key: TagKey, lock: LockRevs, max_age: timedelta) -> ConditionResult | None:
    """The cached result for ``key`` under ``lock`` if younger than
    ``max_age``. A MET ``version`` result is returned at any age: it is
    judged on the locked revisions alone, so it cannot regress under the
    same ``lock``, while a re-check would compare against a channel that
    has since moved on."""
    try:
        data = json.loads(_path(key).read_text())
    except (OSError, ValueError):
        return None
    if data.get("key") != key.key or data.get("lock") != [
        lock.nixpkgs,
        lock.nixpkgs_master,
    ]:
        return None
    result = value_to_type(ConditionResult, data["result"])
    final = key.condition == Condition.VERSION and result.verdict == Verdict.MET
    if not final and datetime.now(UTC) - result.evidence.checked_at >= max_age:
        return None
    return result


async def get(key: TagKey, lock: LockRevs, max_age: timedelta) -> ConditionResult:
    """The cached result if younger than ``max_age``, else a fresh check
    (heartbeating), which is stored. Raises as ``conditions.check``."""
    if (hit := cached(key, lock, max_age)) is not None:
        return hit
    result = await heartbeating(conditions.check(key, lock))
    path = _path(key)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(
        json.dumps(
            {
                "key": key.key,
                "lock": [lock.nixpkgs, lock.nixpkgs_master],
                "result": result,
            },
            cls=AdvancedJSONEncoder,
        )
    )
    tmp.rename(path)
    return result
