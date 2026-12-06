"""pr-build.yml runs a WaitForUpstream PR fail-closed (design §6.3): it is
recognised as a bot run, gets only the pull-only Attic token, and never
pushes to Attic. The pieces are pinned as written, like the sandbox values
in test_ci_sandbox.py; a change to them must be made here too, by hand."""

import os
from pathlib import Path

import pytest
import yaml

pytestmark = pytest.mark.unit

BOT_RUN = (
    "${{ startsWith(github.head_ref, 'wait-for/') || (vars.WFU_BOT_LOGIN != '' && "
    "(github.event.pull_request.user.login == vars.WFU_BOT_LOGIN || "
    "github.actor == vars.WFU_BOT_LOGIN)) }}"
)
TOKEN_ENV = {
    "PUSH_TOKEN": "${{ env.BOT_RUN != 'true' && secrets.ATTIC_TOKEN || '' }}",
    "PULL_TOKEN": "${{ env.BOT_RUN == 'true' && secrets.ATTIC_PULL_TOKEN || '' }}",
}
TOKEN_RUN = """\
if [ "$BOT_RUN" = true ]; then
  [ -n "$PULL_TOKEN" ] || { echo "::error::ATTIC_PULL_TOKEN is not set"; exit 1; }
  echo "ATTIC_TOKEN=$PULL_TOKEN" >> "$GITHUB_ENV"
else
  echo "ATTIC_TOKEN=$PUSH_TOKEN" >> "$GITHUB_ENV"
fi
"""
PUSH_IF = "env.BOT_RUN != 'true'"
ASSERT_IF = "env.BOT_RUN == 'true' && steps.push.outcome != 'skipped'"


def text() -> str:
    path = os.environ.get("WFU_PR_BUILD_YML") or (
        Path(__file__).resolve().parents[6] / ".github/workflows/pr-build.yml"
    )
    return Path(path).read_text()


def steps() -> list[tuple[str, dict]]:
    return [
        (name, step)
        for name, job in yaml.safe_load(text())["jobs"].items()
        for step in job["steps"]
    ]


def test_bot_run_recognises_wait_for_branches():
    workflow = yaml.safe_load(text())
    assert workflow["env"]["BOT_RUN"] == BOT_RUN
    assert not [n for n, j in workflow["jobs"].items() if "BOT_RUN" in j.get("env", {})]


def test_bot_run_gets_only_the_pull_token():
    selects = [s for _, s in steps() if s.get("name") == "Select Attic token"]
    assert len(selects) == 1
    assert selects[0]["env"] == TOKEN_ENV
    assert selects[0]["run"] == TOKEN_RUN
    # The push token is named nowhere else, so no other step can hand it
    # to a bot run.
    assert text().count("secrets.ATTIC_TOKEN") == 1


def test_attic_push_is_skipped_for_bot_runs():
    pushes = [
        (job, s)
        for job, s in steps()
        if "attic-client -- push"
        in s.get("run", "") + s.get("with", {}).get("command", "")
    ]
    assert pushes
    assert all(s.get("if") == PUSH_IF for _, s in pushes), pushes
    for job in {job for job, _ in pushes}:
        assert any(s.get("if") == ASSERT_IF for j, s in steps() if j == job), job
