"""Failure paths around the clone lock, the git transport, GitHub's 403s,
bot identity and races inside the push window."""

import asyncio
import base64
import json
import os
import shutil
from datetime import UTC, datetime, timedelta
from pathlib import Path

import brotli
import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import A_NIX_REMOVED, KEY, LOCK_MASTER, LOCK_NIXPKGS
from tests.fakes.hub import APP, BOT
from wfu import activities, errors, evidence, gate, github, render, repo, timing
from wfu.models import AttemptLog, Condition, Phase, RecordComment, TagKey, Verdict

pytestmark = pytest.mark.act

UNFORMATTED = "{ pkgs, ... }:\n{\n  bar   =   1;\n}\n"


async def _fails(world, fn, *args) -> ApplicationError:
    with pytest.raises(ApplicationError) as info:
        await world.run(fn, *args)
    return info.value


def _after_gate(monkeypatch, effect) -> None:
    """Run ``effect`` once the push's gate has passed, inside the push window
    (after the fetch, before git push)."""
    original = gate.check

    async def check(*args):
        found = await original(*args)
        effect()
        return found

    monkeypatch.setattr(gate, "check", check)


def _hook(world, name: str, script: str) -> None:
    hook = world.remote.bare / "hooks" / name
    hook.write_text(f"#!{shutil.which('bash')}\n{script}\n")
    hook.chmod(0o755)


# --- the clone lock ------------------------------------------------------------


async def test_I01_push_waiting_on_clone_lock_heartbeats(world, monkeypatch):
    monkeypatch.setattr(evidence, "HEARTBEAT_EVERY", 0.01)
    await repo.LOCK.acquire()
    task = asyncio.create_task(world.run(activities.push_branch, world.req()))
    await asyncio.sleep(0.3)
    assert not task.done() and len(world.heartbeats) >= 5
    repo.LOCK.release()
    assert (await task).head == world.remote.head(KEY.branch)


# --- packages cache ------------------------------------------------------------


async def test_C11_concurrent_version_checks_share_packages_cache(world):
    pkgs = {"herdr-core": {"version": "0.1.22"}, "herdr-desktop": {"version": "0.1.16"}}
    pkgs |= {f"filler{i}": {"version": "1"} for i in range(20000)}
    world.hub.packages_br = brotli.compress(json.dumps({"packages": pkgs}).encode())
    world.hub.channel_rev = LOCK_NIXPKGS
    world.hub.delays.append((r"packages\.json\.br$", 0.2))
    for attr, v in (("herdr-core", "0.1.22"), ("herdr-desktop", "0.1.16")):
        path = f"pkgs/by-name/he/{attr}/package.nix"
        world.hub.contents[(path, LOCK_MASTER)] = f'  version = "{v}";\n'
    keys = [
        TagKey(Condition.VERSION, "herdr-core>=0.1.21"),
        TagKey(Condition.VERSION, "herdr-desktop>=0.1.16"),
    ]
    results = await asyncio.gather(
        *(world.run(activities.check_condition, k) for k in keys)
    )
    assert [r.verdict for r in results] == [Verdict.MET, Verdict.MET]
    assert len(world.hub.requests("GET", r"packages\.json\.br$")) == 1
    cache = Path(os.environ["WFU_STATE_DIR"]) / "packages"
    assert [p.name for p in cache.iterdir()] == [f"{world.hub.channel_release}.json.br"]


# --- git transport -----------------------------------------------------------


async def test_S03_extraheader_sent_over_http_and_refusal_is_auth_failed(
    world, monkeypatch
):
    monkeypatch.setenv(
        "WFU_GIT_URL", f"http://127.0.0.1:{world.hub.port}/gitsrv/owner/repo.git"
    )
    async with repo.locked():
        with pytest.raises(ApplicationError) as info:
            await repo.fetch()
    err = info.value
    assert err.type == errors.GITHUB_AUTH_FAILED and err.non_retryable
    [token] = world.hub.tokens
    header = base64.b64encode(f"x-access-token:{token}".encode()).decode()
    seen = [s for s in world.hub.seen if s.host == "gitsrv"]
    assert seen and seen[0].headers["Authorization"] == f"basic {header}"
    assert token not in str(err) and header not in str(err)
    assert github._tokens == {}


async def test_G10_push_refused_by_remote_is_transient_with_remote_unchanged(world):
    _hook(world, "pre-receive", "exit 1")
    err = await _fails(world, activities.push_branch, world.req())
    assert err.type == errors.GITHUB_TRANSIENT
    assert world.remote.head(KEY.branch) is None
    # The failed push dropped the cached token: the re-fetch minted another.
    assert sum(p == github.PUSH for p in world.hub.tokens.values()) == 2


# --- 403 handling ---------------------------------------------------------------


async def test_G02_secondary_limit_without_retry_after(world):
    world.hub.fail(
        "GET",
        r"/repos/up/stream/issues/1",
        403,
        body={"message": "You have exceeded a secondary rate limit. Please wait."},
    )
    err = await _fails(world, activities.check_condition, KEY)
    assert err.type == errors.GITHUB_TRANSIENT
    assert err.next_retry_delay == timedelta(seconds=github.SECONDARY_LIMIT_DELAY)


async def test_G02_429_without_headers_is_transient(world):
    world.hub.fail("POST", r"/issues/590/comments", 429)
    record = RecordComment(KEY, Phase.NEEDS_HUMAN, 1, 1)
    assert (
        await _fails(world, activities.write_record, record)
    ).type == errors.GITHUB_TRANSIENT


async def test_K08_record_write_403_with_issue_open_is_not_unavailable(world):
    world.hub.fail(
        "POST",
        r"/issues/590/comments",
        403,
        body={"message": "Resource not accessible by integration"},
    )
    err = await _fails(
        world, activities.write_record, RecordComment(KEY, Phase.NEEDS_HUMAN, 1, 1)
    )
    assert err.type != errors.TRACKING_ISSUE_UNAVAILABLE


async def test_K08_find_record_with_tracking_issue_deleted(world):
    del world.hub.issues[("owner/repo", 590)]
    err = await _fails(world, activities.find_record_for_key, KEY)
    assert err.type == errors.TRACKING_ISSUE_UNAVAILABLE and err.non_retryable


async def test_K08_closed_tracking_issue_still_readable(world):
    await world.run(
        activities.write_record, RecordComment(KEY, Phase.NEEDS_HUMAN, 1, 1)
    )
    world.hub.issues[("owner/repo", 590)]["state"] = "closed"
    assert (
        await world.run(activities.find_record_for_key, KEY)
    ).record.phase == Phase.NEEDS_HUMAN


async def test_G04_under_scoped_token_is_refused_by_fake_permissions(
    world, monkeypatch
):
    monkeypatch.setattr(github, "PULLS", github.PULLS_READ)
    await world.run(activities.push_branch, world.req())
    err = await _fails(
        world, activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    assert "403" in str(err)


# --- bot identity ----------------------------------------------------------------


async def test_K04_bot_identity_rules(world):
    body = render.record_comment(KEY, RecordComment(KEY, Phase.DONE, 1, 1), [])
    world.hub.add_comment(
        590, body, user=BOT | {"id": 9}, app=APP
    )  # same login, other id
    world.hub.add_comment(590, body, user=BOT, app={"slug": "other"})
    assert (await world.run(activities.find_record_for_key, KEY)).record is None
    world.hub.add_comment(590, body, user=BOT, app=None)  # field absent: accepted
    assert (
        await world.run(activities.find_record_for_key, KEY)
    ).record.phase == Phase.DONE


async def test_I05_record_lookup_follows_pagination(world):
    world.hub.page_size = 2
    for i in range(5):
        world.hub.add_comment(
            590, f"chatter {i}", user={"login": "x", "type": "User", "id": 1}, app=None
        )
    await world.run(
        activities.write_record, RecordComment(KEY, Phase.NEEDS_HUMAN, 1, 1)
    )
    await world.run(
        activities.write_record, RecordComment(KEY, Phase.NEEDS_HUMAN, 2, 1)
    )
    assert len(world.hub.comments_on(590)) == 1
    assert (
        await world.run(activities.find_record_for_key, KEY)
    ).record.attempts_counted == 2


# --- prompt context, grep -------------------------------------------------------------


async def test_X02_prompt_context_sites_from_branch_base_on_attempt2(world):
    one = await world.run(activities.push_branch, world.req())
    sites, _ = await repo.prompt_context(KEY, one.head)
    assert [(s.path, s.line) for s in sites] == [("overlays/a.nix", 4)]


async def test_P24_grep_failure_is_an_error_not_key_gone(world, monkeypatch, tmp_path):
    real = shutil.which("git")
    bindir = tmp_path / "badgit"
    bindir.mkdir()
    (bindir / "git").write_text(
        f'#!{shutil.which("bash")}\nif [ "$1" = grep ]; then echo fatal >&2; exit 128; fi\nexec {real} "$@"\n'
    )
    (bindir / "git").chmod(0o755)
    monkeypatch.setenv("PATH", f"{bindir}:{os.environ['PATH']}")
    with pytest.raises(repo.GitError):
        await world.run(activities.push_branch, world.req())
    assert world.remote.head(KEY.branch) is None


# --- races in the push window -------------------------------------------------------


async def test_P07_regeneration_rejected_when_remote_moved_after_fetch(
    world, monkeypatch
):
    one = await world.run(activities.push_branch, world.req())
    world.base = world.advance_master(30)
    diff = world.remote.diff(world.base, {"overlays/a.nix": A_NIX_REMOVED})
    moved = []
    _after_gate(
        monkeypatch,
        lambda: moved.append(
            world.remote.commit(
                KEY.branch,
                {"overlays/a.nix": A_NIX_REMOVED + "\n"},
                "fix(x): other bot attempt",
                who=world.bot(),
            )
        ),
    )
    req = world.req(
        attempt=2,
        job_id="j2",
        start_sha=world.base,
        diff=diff,
        expected_remote=one.head,
    )
    err = await _fails(world, activities.push_branch, req)
    assert err.type == errors.PATCH_DOES_NOT_APPLY
    assert world.remote.head(KEY.branch) == moved[0] != one.head


async def test_Z01_branch_deleted_during_push_is_pr_closed(world, monkeypatch):
    one = await world.run(activities.push_branch, world.req())
    pr = await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    diff = world.remote.diff(
        one.head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )

    def merge():
        world.hub.pulls[("owner/repo", pr.number)] |= {
            "state": "closed",
            "merged": True,
            "merged_at": "x",
        }
        world.remote.delete(KEY.branch)

    _after_gate(monkeypatch, merge)
    req = world.req(
        attempt=2, job_id="j2", start_sha=one.head, diff=diff, expected_remote=one.head
    )
    err = await _fails(world, activities.push_branch, req)
    assert err.type == errors.PR_CLOSED
    assert world.remote.head(KEY.branch) is None


# --- final pushes ------------------------------------------------------------------


async def test_P11_final_push_lost_completion_reports_lint_facts(world):
    req = world.req(
        diff=world.remote.diff(world.base, {"overlays/a.nix": UNFORMATTED}), final=True
    )
    first = await world.run(activities.push_branch, req)
    again = await world.run(activities.push_branch, req)
    assert again.head == first.head and again.lint_facts == first.lint_facts
    assert again.lint_facts and again.lint_facts.lint[0].tool == "nixfmt"


async def test_P22_final_push_auth_failed(world):
    world.hub.installation_ok = False
    err = await _fails(world, activities.push_branch, world.req(final=True))
    assert (
        err.type == errors.GITHUB_AUTH_FAILED and world.remote.head(KEY.branch) is None
    )


# --- evidence refresh interval --------------------------------------------------------


async def test_C02_early_poll_refreshes_evidence(world):
    await world.run(activities.check_condition, KEY)
    path = Path(os.environ["WFU_STATE_DIR"]) / "evidence" / f"{KEY.h16}.json"
    data = json.loads(path.read_text())
    early = timing.POLL_INTERVAL - timing.POLL_JITTER
    data["result"]["evidence"]["checked_at"] = (datetime.now(UTC) - early).isoformat()
    path.write_text(json.dumps(data))
    await world.run(activities.check_condition, KEY)
    assert len(world.hub.requests("GET", r"/repos/up/stream/pulls/1$")) == 2


async def test_X06_run_path_with_ref_suffix_is_pr_build(world):
    from tests.core.test_github import _run

    res = await world.run(activities.push_branch, world.req())
    await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    world.hub.runs = [
        _run(
            world,
            9,
            None,
            status="queued",
            head=res.head,
            path=".github/workflows/pr-build.yml@refs/pull/1/merge",
        )
    ]
    assert (await world.run(activities.ci_status, KEY, res.head)).run_id == 9
