"""Fixtures for every test."""

import pytest


@pytest.fixture(autouse=True)
def hold_switch_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """The hold switch fails closed (wfu.hold), so tests that exercise the
    real effect activities turn it off; a test that needs it sets it."""
    monkeypatch.setenv("WFU_HOLD_BEFORE_EDIT", "0")
