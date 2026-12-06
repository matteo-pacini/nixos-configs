"""Every pr-build.yml job that installs Nix sandboxes the PR's Nix (design
§6.3): a bot PR's Nix never evaluates or builds unsandboxed."""

import os
import re
from pathlib import Path

import pytest
import yaml

pytestmark = pytest.mark.unit

INSTALL = "nixbuild/nix-quick-install-action@"
USERNS = "kernel.apparmor_restrict_unprivileged_userns=0"
# Literal, or an expression that is 'true' at least for bot runs.
SANDBOX = re.compile(r"^sandbox = (true|\$\{\{.*'true'.*\}\})$", re.M)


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
    assert SANDBOX.search(conf), conf
    # Linux runners refuse the sandbox without this, and fallback is off.
    assert any(USERNS in s.get("run", "") for s in steps[:install]), name
