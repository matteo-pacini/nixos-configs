"""Fixtures for every test."""

import pytest


@pytest.fixture(autouse=True)
def hold_switch_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """The hold switch fails closed (wfu.hold), so tests that exercise the
    real effect activities turn it off; a test that needs it sets it."""
    monkeypatch.setenv("WFU_HOLD_BEFORE_EDIT", "0")


def pytest_collection_modifyitems(
    config: pytest.Config, items: list[pytest.Item]
) -> None:
    """Work units for xdist's loadgroup. A test on the shared workflow server
    (``ts2_env``) or on DEV-R is a unit of its own: each starts its own World
    and key, and a server starts in well under a second, so the long workflow
    files spread across workers. Any other file is one unit, since its tests
    may share a module-scoped server or fixture in order.

    Under xdist the ``slow`` rows come first among the one-test units, which
    xdist hands out in collection order once the bigger units are out, so the
    longest rows do not start last and end the run alone. A run without xdist
    keeps the file order."""
    if hasattr(config, "workerinput"):
        items.sort(key=lambda item: item.get_closest_marker("slow") is None)
    for item in items:
        if "ts2_env" in item.fixturenames or item.get_closest_marker("devr"):
            group = item.nodeid
        else:
            group = item.nodeid.split("::")[0]
        item.add_marker(pytest.mark.xdist_group(group))
