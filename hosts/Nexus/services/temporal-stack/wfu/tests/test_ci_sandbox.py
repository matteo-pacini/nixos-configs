"""Every pr-build.yml job that installs Nix sandboxes the PR's Nix (design
§6.3): a bot PR's Nix never evaluates or builds unsandboxed."""

import os
from pathlib import Path

import pytest
import yaml

pytestmark = pytest.mark.unit

INSTALL = "nixbuild/nix-quick-install-action@"
USERNS = "kernel.apparmor_restrict_unprivileged_userns=0"
# The only accepted values, pinned: each is true for every bot run, on
# Linux and Darwin. A new form must be added here, and checked, by hand.
SANDBOX_VALUES = {
    "true",
    "${{ (runner.os == 'Linux' || env.BOT_RUN == 'true') && 'true' || 'false' }}",
    "${{ (runner.os == 'Linux' || env.BOT_RUN == 'true') && 'true' || 'relaxed' }}",
}


def sandbox_ok(conf: str) -> bool:
    """``conf`` sets sandbox exactly once, to an accepted value."""
    values = [
        line.strip().removeprefix("sandbox =").strip()
        for line in conf.splitlines()
        if line.strip().startswith("sandbox =")
    ]
    return len(values) == 1 and values[0] in SANDBOX_VALUES


def jobs() -> dict:
    path = os.environ.get("WFU_PR_BUILD_YML") or (
        Path(__file__).resolve().parents[6] / ".github/workflows/pr-build.yml"
    )
    return yaml.safe_load(Path(path).read_text())["jobs"]


def nix_jobs() -> dict:
    return {
        name: job
        for name, job in jobs().items()
        if any(INSTALL in s.get("uses", "") for s in job["steps"])
    }


def test_pr_build_has_jobs_that_install_nix():
    assert {"eval", "repo-lint", "pr-build", "nexus-temporal-changes"} <= set(
        nix_jobs()
    )


@pytest.mark.parametrize("name", sorted(nix_jobs()))
def test_pr_build_job_sandboxes_without_fallback(name):
    steps = nix_jobs()[name]["steps"]
    install = next(i for i, s in enumerate(steps) if INSTALL in s.get("uses", ""))
    conf = steps[install].get("with", {}).get("nix_conf", "")
    assert "sandbox-fallback = false" in conf.splitlines(), conf
    assert sandbox_ok(conf), conf
    # Linux runners refuse the sandbox without this, and fallback is off.
    assert any(USERNS in s.get("run", "") for s in steps[:install]), name


@pytest.mark.parametrize(
    "value",
    [
        # Not true for every bot run; the first three contain 'true',
        # which a substring check would accept.
        "${{ env.BOT_RUN == 'true' && 'false' || 'true' }}",
        "${{ runner.os == 'Linux' && 'true' || 'false' }}",
        "${{ 'true' == 'false' }}",
        "false",
        "relaxed",
    ],
)
def test_sandbox_rejects_values_not_true_for_bot_runs(value):
    assert not sandbox_ok(f"sandbox = {value}\nsandbox-fallback = false\n")
