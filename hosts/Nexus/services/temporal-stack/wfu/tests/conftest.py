"""Fixtures for every test."""

from collections.abc import Iterator

import pytest


@pytest.fixture(autouse=True, scope="session")
def own_home(tmp_path_factory: pytest.TempPathFactory) -> Iterator[None]:
    """A HOME per pytest process: the claude and temporal CLIs write under it
    (``~/.claude.json``, ``~/.config/temporalio``), and xdist workers must not
    share those files."""
    with pytest.MonkeyPatch.context() as mp:
        mp.setenv("HOME", str(tmp_path_factory.mktemp("home")))
        yield


@pytest.fixture(autouse=True)
def hold_switch_off(monkeypatch: pytest.MonkeyPatch) -> None:
    """The hold switch fails closed (wfu.hold), so tests that exercise the
    real effect activities turn it off; a test that needs it sets it."""
    monkeypatch.setenv("WFU_HOLD_BEFORE_EDIT", "0")


# tryfirst: xdist reads the xdist_group marks in its own
# pytest_collection_modifyitems, which would otherwise run before this one.
@pytest.hookimpl(tryfirst=True)
def pytest_collection_modifyitems(
    config: pytest.Config, items: list[pytest.Item]
) -> None:
    """Work units for xdist's loadgroup, set in its workers only; a run
    without xdist is left as collected.

    A test on the shared workflow server (``ts2_env``) or on DEV-R is a unit
    of its own: each starts its own World and key, and a server starts in
    well under a second, so the long workflow files spread across workers.
    Any other file is one unit, since its tests may share a module-scoped
    server or fixture in order.

    The check runs with --no-loadscope-reorder, so xdist hands out units in
    the order sorted here: the ``slow`` rows, then the file units, then the
    other one-test units. The longest rows start first and do not end the run
    alone, and the short one-test units fill in at the end."""
    if not hasattr(config, "workerinput"):
        return
    units: dict[pytest.Item, str] = {}
    for item in items:
        if "ts2_env" in item.fixturenames or item.get_closest_marker("devr"):
            units[item] = item.nodeid
        else:
            units[item] = item.nodeid.split("::")[0]
        item.add_marker(pytest.mark.xdist_group(units[item]))
    items.sort(
        key=lambda item: (
            not item.get_closest_marker("slow"),
            units[item] == item.nodeid,
        )
    )
