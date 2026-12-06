"""GitHub App auth, rate limits and token handling (design §6.1, G and S
rows)."""

import base64
import os
import time
from pathlib import Path

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import KEY
from tests.fakes import fakegit
from wfu import activities, errors, github

pytestmark = pytest.mark.act


async def _fails(world, fn, *args) -> ApplicationError:
    with pytest.raises(ApplicationError) as info:
        await world.run(fn, *args)
    return info.value


async def test_G01_primary_rate_limit_sets_retry_delay(world):
    reset = int(time.time()) + 40 * 60
    world.hub.fail(
        "GET",
        r"/repos/up/stream/issues/1",
        403,
        headers={"x-ratelimit-remaining": "0", "x-ratelimit-reset": str(reset)},
    )
    err = await _fails(world, activities.check_condition, KEY)
    assert err.type == errors.GITHUB_TRANSIENT
    assert err.next_retry_delay.total_seconds() >= 40 * 60 - 5
    assert not world.hub.requests("GET", r"/pulls/1$")
    assert (await world.run(activities.check_condition, KEY)).verdict == "met"


async def test_G02_secondary_rate_limit_retry_after(world):
    world.hub.fail(
        "GET", r"/repos/up/stream/issues/1", 403, headers={"retry-after": "60"}
    )
    err = await _fails(world, activities.check_condition, KEY)
    assert (
        err.type == errors.GITHUB_TRANSIENT
        and err.next_retry_delay.total_seconds() == 60
    )


async def test_G03_transient_5xx_then_success_one_effect(world):
    world.hub.fail("POST", r"/issues/590/comments", 502, times=2)
    from wfu.models import CommentKind, CommentRequest

    req = CommentRequest(KEY, CommentKind.CLAUDE_AUTH, "n1")
    for _ in range(2):
        err = await _fails(world, activities.comment, req)
        assert err.type == errors.GITHUB_TRANSIENT
    await world.run(activities.comment, req)
    assert len(world.hub.comments_on(590)) == 1


async def test_G04_auth_fail_at_mint_401(world):
    world.hub.fail("POST", r"/access_tokens", 401)
    err = await _fails(world, activities.probe_github)
    assert err.type == errors.GITHUB_AUTH_FAILED and err.non_retryable


async def test_G05_key_unreadable_is_auth_failed(world):
    (Path(os.environ["CREDENTIALS_DIRECTORY"]) / "github-app-key").write_text(
        "not a key"
    )
    err = await _fails(world, activities.pr_state, KEY)
    assert err.type == errors.GITHUB_AUTH_FAILED
    (Path(os.environ["CREDENTIALS_DIRECTORY"]) / "github-app-key").unlink()
    assert (
        await _fails(world, activities.probe_github)
    ).type == errors.GITHUB_AUTH_FAILED


async def test_G06_installation_removed_404(world):
    world.hub.fail("POST", r"/access_tokens", 404)
    assert (
        await _fails(world, activities.probe_github)
    ).type == errors.GITHUB_AUTH_FAILED
    world.hub.installation_ok = False
    assert (
        await _fails(world, activities.probe_github)
    ).type == errors.GITHUB_AUTH_FAILED


async def test_G04_revoked_token_mid_life_is_auth_failed_and_dropped(world):
    await world.run(activities.pr_state, KEY)
    world.hub.tokens.clear()
    assert (
        await _fails(world, activities.pr_state, KEY)
    ).type == errors.GITHUB_AUTH_FAILED
    assert github._tokens == {}
    await world.run(activities.probe_github)


async def test_G04_tokens_scoped_to_repo_and_activity_permissions(world):
    await world.run(activities.pr_state, KEY)
    await world.run(activities.scan_master)
    perms = list(world.hub.tokens.values())
    assert github.PULLS_READ in perms and github.READ in perms
    assert all(p.get("pull_requests") != "write" for p in perms)
    assert all("administration" not in p and "workflows" not in p for p in perms)


async def test_S03_token_only_in_git_config_env(world, monkeypatch, tmp_path):
    bindir, logdir = fakegit.install(tmp_path)
    monkeypatch.setenv("PATH", f"{bindir}:{os.environ['PATH']}")
    res = await world.run(activities.push_branch, world.req())
    assert res.head
    [token] = [t for t, p in world.hub.tokens.items() if p == github.PUSH]
    header = base64.b64encode(f"x-access-token:{token}".encode()).decode()
    calls = fakegit.calls(logdir)
    pushes = [c for c in calls if c[0][0] == "push"]
    assert pushes
    for argv, env in calls:
        assert not any(token in a or header in a for a in argv)
        carrying = {k for k, v in env.items() if token in v or header in v}
        assert carrying <= {k for k in env if k.startswith("GIT_CONFIG_VALUE_")}
    for _argv, env in pushes:
        n = int(env["GIT_CONFIG_COUNT"])
        pairs = {
            env[f"GIT_CONFIG_KEY_{i}"]: env[f"GIT_CONFIG_VALUE_{i}"] for i in range(n)
        }
        [key] = [k for k in pairs if k.endswith(".extraheader")]
        assert (
            key.startswith("http.") and pairs[key] == f"AUTHORIZATION: basic {header}"
        )
        assert pairs["core.hooksPath"] == "/dev/null"
    assert token not in os.environ.values()
    config = (
        Path(os.environ["WFU_STATE_DIR"]) / "repo" / ".git" / "config"
    ).read_text()
    assert token not in config and header not in config


async def test_S04_log_redirect_carries_no_authorization(world):
    from wfu import cifacts

    world.hub.runs = [_run(world, 11, "failure")]
    world.hub.jobs[11] = [
        {
            "id": 77,
            "name": "repo-lint",
            "conclusion": "failure",
            "steps": [{"name": "Run repo lints", "conclusion": "failure", "number": 3}],
        }
    ]
    world.hub.logs[77] = (
        "2026-12-01T00:00:00Z ##[error]Process completed with exit code 1.\n"
    )
    await world.run(activities.push_branch, world.req())
    world.hub.runs[0]["head_sha"] = world.remote.head(KEY.branch)
    facts = await cifacts.fetch_facts(KEY, 11, 1)
    assert facts.failures and facts.failures[0].exit_code == 1
    [blob] = world.hub.blob_seen
    assert "Authorization" not in blob.headers
    assert (
        world.hub.requests("GET", r"/actions/jobs/77/logs")[0]
        .headers["Authorization"]
        .startswith("token ")
    )


def _run(
    world,
    run_id: int,
    conclusion: str | None,
    status: str = "completed",
    head: str | None = None,
    number: int = 1,
    path: str = ".github/workflows/pr-build.yml",
) -> dict:
    return {
        "id": run_id,
        "run_number": number,
        "run_attempt": 1,
        "status": status,
        "conclusion": conclusion,
        "head_sha": head or "0" * 40,
        "head_branch": KEY.branch,
        "event": "pull_request",
        "path": path,
        "head_repository": {"full_name": "owner/repo"},
    }
