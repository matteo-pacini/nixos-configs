"""The hold switch in the activities: H05 (it fails closed), H11 (the
tracking table and record text), H18 (the effect activities refuse while
held)."""

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import KEY, OTHER, REPO
from wfu import activities, errors
from wfu.models import AttemptLog, ParkReason, Phase, RecordComment


@pytest.mark.unit
@pytest.mark.parametrize(
    ("value", "held"),
    [
        ("0", False),
        (None, True),
        ("1", True),
        ("", True),
        (" 0", True),
        ("false", True),
    ],
)
async def test_H05_hold_switch_fails_closed(monkeypatch, value, held):
    if value is None:
        monkeypatch.delenv("WFU_HOLD_BEFORE_EDIT", raising=False)
    else:
        monkeypatch.setenv("WFU_HOLD_BEFORE_EDIT", value)
    assert await activities.hold_before_edit() is held


@pytest.mark.act
async def test_H11_table_and_record_after_hold(world):
    held = RecordComment(KEY, Phase.HELD, 0, 1, ParkReason.HELD_BEFORE_EDIT)
    await world.run(activities.write_record, held)
    await world.run(activities.write_record, RecordComment(OTHER, Phase.PREPARE, 1, 2))
    await world.run(activities.render_tracking_issue)
    table = world.hub.issues[(REPO, 590)]["body"]
    assert f"`{KEY.key}`" in table and "| `held` |" in table
    assert f"`{OTHER.key}`" not in table
    [body] = [c["body"] for c in world.hub.comments_on(590) if "`held`" in c["body"]]
    assert "parked" not in body and "Delete this comment" not in body
    # Rewritten on release: no longer in the table, its counts still read.
    for phase in (Phase.WAITING, Phase.PUSH, Phase.FINAL):
        rewrite = RecordComment(KEY, phase, 0, 1)
        await world.run(activities.write_record, rewrite)
        await world.run(activities.render_tracking_issue)
        assert f"`{KEY.key}`" not in world.hub.issues[(REPO, 590)]["body"], phase
    found = await world.run(activities.find_record_for_key, KEY)
    assert found.record.sessions_used == 1


@pytest.mark.act
async def test_H18_push_and_pr_refuse_while_held(world, monkeypatch):
    monkeypatch.setenv("WFU_HOLD_BEFORE_EDIT", "1")
    calls = (
        (activities.push_branch, world.req()),
        (activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)),
    )
    for fn, *args in calls:
        with pytest.raises(ApplicationError) as e:
            await world.run(fn, *args)
        assert e.value.type == errors.HELD_BEFORE_EDIT and e.value.non_retryable
    assert world.hub.requests("POST", r"/pulls$") == []
    assert world.remote.head(KEY.branch) is None
