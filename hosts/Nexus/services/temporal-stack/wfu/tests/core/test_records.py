"""Records, notices, the tracking issue, scans and the Claude-side helpers
(design §3.1, §2.1; I, K, U13, Z-06 rows)."""

import asyncio
import contextlib
import subprocess
from datetime import timedelta

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import A_NIX_REMOVED, KEY, OTHER, REPO, W
from tests.fakes.hub import OWNER
from wfu import activities, errors, records, render, repo, timing
from wfu.models import (
    AttemptLog,
    CommentKind,
    CommentRequest,
    ParkReason,
    Phase,
    RecordComment,
)

pytestmark = pytest.mark.act


def rec(key=KEY, phase=Phase.NEEDS_HUMAN, **kw) -> RecordComment:
    return RecordComment(key, phase, kw.pop("attempts", 1), kw.pop("sessions", 2), **kw)


async def test_I05_concurrent_keys_one_comment_each_and_derived_table(world):
    await asyncio.gather(
        world.run(
            activities.write_record, rec(park_reason=ParkReason.ATTEMPTS_EXHAUSTED)
        ),
        world.run(activities.write_record, rec(OTHER)),
        world.run(activities.write_record, rec(attempts=2)),
    )
    bodies = [c["body"] for c in world.hub.comments_on(590)]
    assert len(bodies) == 2
    await world.run(activities.render_tracking_issue)
    table = world.hub.issues[(REPO, 590)]["body"]
    assert f"`{KEY.key}`" in table and f"`{OTHER.key}`" in table
    found = await world.run(activities.find_record_for_key, KEY)
    assert found.record.attempts_counted == 2
    patches = len(world.hub.requests("PATCH", r"/issues/590$"))
    await world.run(activities.render_tracking_issue)
    assert len(world.hub.requests("PATCH", r"/issues/590$")) == patches


async def test_I05_write_record_twice_one_comment(world):
    await world.run(activities.write_record, rec())
    await world.run(activities.write_record, rec())
    assert len(world.hub.comments_on(590)) == 1


async def test_I05_write_record_alone_refreshes_the_table(world):
    await world.run(
        activities.write_record,
        rec(phase=Phase.HELD, park_reason=ParkReason.HELD_BEFORE_EDIT),
    )
    table = world.hub.issues[(REPO, 590)]["body"]
    assert f"`{KEY.key}` | `held`" in table


async def test_I05_concurrent_write_records_both_in_the_table(world, monkeypatch):
    # A's render pauses after reading the comments until B's write_record
    # returns, or 1 s: unserialised, B renders both rows and A's later PATCH
    # drops B's.
    rendering: set[asyncio.Task] = set()
    paused = asyncio.Event()
    other_done = asyncio.Event()
    render_body, bot_comments = records._render, records.bot_comments

    async def marked_render() -> None:
        rendering.add(asyncio.current_task())
        await render_body()

    async def gated_bot_comments(*args):
        comments = await bot_comments(*args)
        if asyncio.current_task() in rendering and not paused.is_set():
            paused.set()
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(other_done.wait(), 1)
        return comments

    monkeypatch.setattr(records, "_render", marked_render)
    monkeypatch.setattr(records, "bot_comments", gated_bot_comments)

    async def other() -> None:
        await paused.wait()
        await world.run(activities.write_record, rec(OTHER))
        other_done.set()

    await asyncio.gather(world.run(activities.write_record, rec()), other())
    table = world.hub.issues[(REPO, 590)]["body"]
    assert f"`{KEY.key}`" in table and f"`{OTHER.key}`" in table


@pytest.mark.parametrize("failure", ["patch_502", "unexpected", "slow"])
async def test_I05_failed_table_refresh_keeps_the_record_write(
    world, monkeypatch, caplog, failure
):
    if failure == "patch_502":
        world.hub.fail("PATCH", r"/issues/590$", 502)
    elif failure == "unexpected":

        async def boom() -> None:
            raise RuntimeError("render broke")

        monkeypatch.setattr(activities.records, "render_tracking_issue", boom)
    else:
        monkeypatch.setattr(timing, "RECORD_RENDER_TIMEOUT", timedelta(seconds=0.1))
        monkeypatch.setattr(
            activities.records, "render_tracking_issue", asyncio.Event().wait
        )
    await world.run(activities.write_record, rec())
    assert len(world.hub.comments_on(590)) == 1
    assert f"`{KEY.key}`" not in (world.hub.issues[(REPO, 590)]["body"] or "")
    assert "refreshing the tracking issue table failed" in caplog.text


async def test_K04_forged_record_ignored(world):
    forged = render.record_comment(KEY, rec(phase=Phase.DONE), [])
    world.hub.add_comment(590, forged, user=OWNER, app=None)
    world.hub.add_comment(
        590,
        forged,
        user={"login": "wfu-test[bot]", "type": "Bot"},
        app={"slug": "other-app"},
    )
    log = render.log_comment(KEY, AttemptLog(3, 6, "0" * 40))
    await world.run(activities.push_branch, world.req())
    pr = await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    world.hub.add_comment(pr.number, log, user=OWNER, app=None)
    found = await world.run(activities.find_record_for_key, KEY)
    assert found.record is None and found.log.attempts == 1


async def test_K04_forged_pr_by_another_user_ignored(world):
    world.hub.add_pull(KEY.branch, "0" * 40, state="closed", merged=True, user=OWNER)
    found = await world.run(activities.find_record_for_key, KEY)
    assert found.pr is None


async def test_K05_strangers_issue_with_same_title_ignored(world):
    world.hub.issues[(REPO, 591)] = {
        "number": 591,
        "state": "open",
        "locked": False,
        "body": "",
        "title": "Wait for upstream",
    }
    world.hub.add_comment(591, render.record_comment(KEY, rec(phase=Phase.DONE), []))
    await world.run(activities.write_record, rec())
    assert len(world.hub.comments_on(590)) == 1
    assert (
        await world.run(activities.find_record_for_key, KEY)
    ).record.phase == Phase.NEEDS_HUMAN


@pytest.mark.parametrize("how", ["closed", "locked", "deleted"])
async def test_K08_tracking_issue_unavailable(world, how):
    issue = world.hub.issues[(REPO, 590)]
    if how == "closed":
        issue["state"] = "closed"
    elif how == "locked":
        issue["locked"] = True
    else:
        del world.hub.issues[(REPO, 590)]
    for fn, arg in (
        (activities.write_record, rec()),
        (activities.render_tracking_issue, None),
    ):
        with pytest.raises(ApplicationError) as info:
            await world.run(fn, *([arg] if arg else []))
        assert (
            info.value.type == errors.TRACKING_ISSUE_UNAVAILABLE
            and info.value.non_retryable
        )


async def test_U13_owner_deletes_record_then_key_has_none(world):
    await world.run(activities.write_record, rec())
    [c] = world.hub.comments_on(590)
    del world.hub.comments[c["id"]]
    found = await world.run(activities.find_record_for_key, KEY)
    assert found.record is None and found.pr is None and found.branch is None


async def test_I03_comment_idempotent_on_record_and_pr(world):
    req = CommentRequest(KEY, CommentKind.CLAUDE_AUTH, "claude-auth-1")
    await world.run(activities.write_record, rec(phase=Phase.AUTH_PARKED_CLAUDE))
    await world.run(activities.comment, req)
    await world.run(activities.comment, req)
    [c] = world.hub.comments_on(590)
    assert c["body"].count("credentials were refused") == 1
    assert (
        await world.run(activities.find_record_for_key, KEY)
    ).record.phase == Phase.AUTH_PARKED_CLAUDE
    await world.run(activities.push_branch, world.req())
    pr = await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    infra = CommentRequest(KEY, CommentKind.INFRA_RERUN, "infra-50")
    await world.run(activities.comment, infra)
    await world.run(activities.comment, infra)
    assert len(world.hub.comments_on(pr.number)) == 2  # marker + one notice


async def test_U07_pr_state_reports_non_bot_commit(world):
    await world.run(activities.push_branch, world.req())
    pr = await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    bot = {"email": "4242+wfu-test[bot]@users.noreply.github.com"}
    world.hub.pr_commits[pr.number] = [{"commit": {"author": bot, "committer": bot}}]
    assert not (await world.run(activities.pr_state, KEY)).non_bot_commit
    world.hub.pr_commits[pr.number].append(
        {
            "commit": {
                "author": {"email": "owner@example.com"},
                "committer": {"email": "noreply@github.com"},
            }
        }
    )
    assert (await world.run(activities.pr_state, KEY)).non_bot_commit


# --- scans -----------------------------------------------------------------


async def test_K06_zero_keys_is_suspicious(world):
    from tests.core.conftest import B_NIX

    await world.run(activities.scan_master)
    world.remote.commit(
        "master",
        {
            "overlays/a.nix": A_NIX_REMOVED,
            "overlays/b.nix": B_NIX.replace(f"{W} closed", "closed"),
        },
        "chore(test): drop all",
    )
    with pytest.raises(ApplicationError) as info:
        await world.run(activities.scan_master)
    assert info.value.type == errors.SUSPICIOUS_SCAN and not info.value.non_retryable


async def test_Z06_large_drop_accepted_on_second_different_sha(world):
    files = {f"overlays/t{i}.nix": f"# {W} closed: x/y#{i}\n" for i in range(6)}
    world.remote.commit("master", files, "chore(test): six tags")
    first = await world.run(activities.scan_master)
    assert len(first.tags) == 8
    world.remote.commit("master", {p: None for p in files}, "chore(test): drop six")
    with pytest.raises(ApplicationError) as info:
        await world.run(activities.scan_master)
    assert info.value.type == errors.SUSPICIOUS_SCAN
    with pytest.raises(ApplicationError):
        await world.run(activities.scan_master)  # same SHA again: still suspicious
    world.advance_master(1)
    accepted = await world.run(activities.scan_master)
    assert {t.key for t in accepted.tags} == {KEY, OTHER}


async def test_C16_scan_reports_sites_lock_and_master_sha(world):
    result = await world.run(activities.scan_master)
    assert result.master_sha == world.remote.head("master")
    assert (
        result.sites_of(KEY)[0].path == "overlays/a.nix"
        and result.sites_of(KEY)[0].line == 4
    )
    assert result.lock.nixpkgs == "1" * 40 and result.lock.nixpkgs_master == "2" * 40


# --- Claude-side helpers ----------------------------------------------------


async def test_P06_prepare_bundle_starts_from_base_then_bot_head(world, tmp_path):
    start, bundle = await repo.prepare_bundle(KEY, world.base, False)
    assert start == world.base
    one = await world.run(activities.push_branch, world.req())
    start, bundle = await repo.prepare_bundle(KEY, world.base, False)
    assert start == one.head
    (tmp_path / "b.bundle").write_bytes(bundle)
    heads = subprocess.run(
        ["git", "bundle", "list-heads", str(tmp_path / "b.bundle")],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    assert one.head in heads and world.remote.head("master") in heads
    fresh, _ = await repo.prepare_bundle(KEY, world.base, True)
    assert fresh == world.base


async def test_P05_prepare_bundle_rejects_non_bot_branch(world):
    await world.run(activities.push_branch, world.req())
    world.remote.commit(KEY.branch, {"README.txt": "user\n"}, "docs(test): user")
    with pytest.raises(ApplicationError) as info:
        await repo.prepare_bundle(KEY, world.base, False)
    assert info.value.type == errors.LEASE_REJECTED


async def test_P23_prepare_bundle_rejects_base_off_master(world):
    with pytest.raises(ApplicationError) as info:
        await repo.prepare_bundle(KEY, "f" * 40, False)
    assert info.value.type == errors.PATCH_DOES_NOT_APPLY


async def test_S01_prompt_context_sites_and_restricted_evidence(world):
    sites, sentence = await repo.prompt_context(KEY, world.base)
    assert [(s.path, s.line) for s in sites] == [("overlays/a.nix", 4)]
    assert sentence == f"Upstream `{KEY.ref}` is merged as `{'a' * 40}`."


# --- reconcile starts ---------------------------------------------------------


class _Desc:
    def __init__(self, status):
        self.status = status


class _Client:
    def __init__(self, running: set[str], failing: set[str]):
        self.running, self.failing, self.started = running, failing, []

    def get_workflow_handle(self, wid):
        client = self

        class H:
            async def describe(self):
                from temporalio.client import WorkflowExecutionStatus
                from temporalio.service import RPCError, RPCStatusCode

                if wid in client.running:
                    return _Desc(WorkflowExecutionStatus.RUNNING)
                raise RPCError("not found", RPCStatusCode.NOT_FOUND, b"")

        return H()

    async def start_workflow(self, name, *, args, id, **kw):
        if id in self.failing:
            raise RuntimeError("boom")
        assert (
            kw["id_conflict_policy"].name == "USE_EXISTING"
            and kw["id_reuse_policy"].name == "ALLOW_DUPLICATE"
        )
        self.started.append((name, args, id))


async def test_K03_ensure_wait_workflows_per_key_error_catch(world):
    from temporalio.testing import ActivityEnvironment

    from wfu.models import Condition, TagKey

    keys = [KEY, OTHER, TagKey(Condition.GREEN, "hydra.nixos.org/job/a/b/c")]
    client = _Client(running={OTHER.workflow_id}, failing={KEY.workflow_id})
    started = await ActivityEnvironment(client=client).run(
        activities.ensure_wait_workflows, keys
    )
    assert started == 1 and [s[2] for s in client.started] == [keys[2].workflow_id]
    assert client.started[0][1] == [keys[2], None]
