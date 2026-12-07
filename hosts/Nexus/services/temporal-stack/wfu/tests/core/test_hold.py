"""H05: the hold switch activity reads WFU_HOLD_BEFORE_EDIT exactly."""

import pytest

from wfu import activities


@pytest.mark.unit
@pytest.mark.parametrize(
    ("value", "held"),
    [
        ("1", True),
        (None, False),
        ("0", False),
        ("", False),
        (" 1", False),
        ("true", False),
    ],
)
async def test_H05_hold_switch_reads_env(monkeypatch, value, held):
    if value is None:
        monkeypatch.delenv("WFU_HOLD_BEFORE_EDIT", raising=False)
    else:
        monkeypatch.setenv("WFU_HOLD_BEFORE_EDIT", value)
    assert await activities.hold_before_edit() is held
