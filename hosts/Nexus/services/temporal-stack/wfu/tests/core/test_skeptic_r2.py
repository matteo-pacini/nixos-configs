"""Skeptic round-2 cases: a met version condition under an unchanged lock,
executable files, orphan wait-for branches, and the packages download's
temporary file."""

import json
import os
from datetime import UTC, datetime, timedelta
from pathlib import Path

import brotli
import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import A_NIX_REMOVED, KEY, LOCK_MASTER, LOCK_NIXPKGS, W
from tests.core.test_gate import _violation, removal, rules
from wfu import activities, conditions, errors, github, records, repo, timing
from wfu.models import AttemptLog, Condition, TagKey, Verdict

VKEY = TagKey(Condition.VERSION, "herdr-core>=0.1.21")
V_NIX = f"""{{ pkgs, ... }}:
{{
  # {W} version: herdr-core >= 0.1.21: https://example.com/r
  herdr = pkgs.herdr-core;
  keep = 1;
}}
"""
V_NIX_REMOVED = "{ pkgs, ... }:\n{\n  keep = 1;\n}\n"


def _age_evidence(key: TagKey, by: timedelta) -> None:
    path = Path(os.environ["WFU_STATE_DIR"]) / "evidence" / f"{key.h16}.json"
    data = json.loads(path.read_text())
    data["result"]["evidence"]["checked_at"] = (datetime.now(UTC) - by).isoformat()
    path.write_text(json.dumps(data))


@pytest.mark.act
async def test_C11_version_met_is_final_under_the_same_lock(world, monkeypatch):
    world.hub.packages_br = brotli.compress(
        json.dumps({"packages": {"herdr-core": {"version": "0.1.22"}}}).encode()
    )
    world.hub.channel_rev = LOCK_NIXPKGS
    world.hub.contents[("pkgs/by-name/he/herdr-core/package.nix", LOCK_MASTER)] = (
        '  version = "0.1.23";\n'
    )
    world.base = world.remote.commit(
        "master", {"overlays/v.nix": V_NIX}, "chore(test): v"
    )
    assert (await world.run(activities.check_condition, VKEY)).verdict == Verdict.MET

    # The channel moves on; the lock does not. The cache is past every age.
    world.hub.channel_rev = "f" * 40
    _age_evidence(VKEY, timedelta(days=3))
    monkeypatch.setattr(timing, "EVIDENCE_REUSE_MAX_AGE", timedelta(0))
    assert (await world.run(activities.check_condition, VKEY)).verdict == Verdict.MET
    _, sentence = await repo.prompt_context(VKEY, world.base)
    assert "`0.1.22`" in sentence
    diff = world.remote.diff(world.base, {"overlays/v.nix": V_NIX_REMOVED})
    res = await world.run(activities.push_branch, world.req(key=VKEY, diff=diff))
    pr = await world.run(
        activities.open_or_update_pr, VKEY, False, AttemptLog(1, 1, world.base)
    )
    assert pr.head_sha == res.head
    channel = [x for x in world.hub.seen if x.host == "channels"]
    assert len(channel) == 1  # only the first check looked at the channel


@pytest.mark.act
async def test_C21_other_conditions_still_expire(world):
    await world.run(activities.check_condition, KEY)
    _age_evidence(KEY, timedelta(days=3))
    await world.run(activities.check_condition, KEY)
    assert len(world.hub.requests("GET", r"/repos/up/stream/pulls/1$")) == 2


@pytest.mark.unit
def test_P09_modifying_an_executable_file_rejected():
    assert "exec_bit" in rules([removal(old_mode="100755", new_mode="100755")])


@pytest.mark.act
async def test_P09_modifying_an_executable_file_via_push(world):
    world.base = world.remote.commit(
        "master", {"scripts/run.sh": "echo a\necho b\n"}, "chore(test): exec", mode="+x"
    )
    diff = world.remote.diff(
        world.base, {"overlays/a.nix": A_NIX_REMOVED, "scripts/run.sh": "echo a\n"}
    )
    assert "exec_bit" in await _violation(world, world.req(diff=diff))


def _orphan(world, who) -> str:
    r = world.remote
    r.git("checkout", "-q", "--orphan", "orphan-tmp")
    r.git("rm", "-rq", "--cached", ".")
    (r.work / "lone.txt").write_text("lone\n")
    r.git("add", "lone.txt")
    r.git("commit", "-q", "-m", "chore(test): orphan", who=who)
    r.git("push", "-q", "-f", "origin", f"HEAD:refs/heads/{KEY.branch}")
    sha = r.git("rev-parse", "HEAD")
    r.git("checkout", "-q", "-f", "master")
    return sha


@pytest.mark.act
@pytest.mark.parametrize("bot_email", [False, True])
async def test_P05_orphan_branch_is_a_takeover(world, bot_email):
    from tests.fakes.gitremote import OWNER

    _orphan(world, world.bot() if bot_email else OWNER)
    record = await world.run(activities.find_record_for_key, KEY)
    assert record.branch and not record.branch.bot_only
    for call in (
        lambda: world.run(
            activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
        ),
        lambda: repo.prepare_bundle(KEY, world.base, False),
        lambda: world.run(activities.push_branch, world.req()),
    ):
        with pytest.raises(ApplicationError) as info:
            await call()
        assert info.value.type == errors.LEASE_REJECTED


@pytest.mark.unit
def test_C12_packages_download_failure_leaves_no_temporary_file(tmp_path, monkeypatch):
    monkeypatch.setenv("WFU_STATE_DIR", str(tmp_path))

    class Broken:
        def __init__(self) -> None:
            self.calls = 0

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def read(self, n: int) -> bytes:
            self.calls += 1
            if self.calls > 1:
                raise ApplicationError("cut", type=errors.GITHUB_TRANSIENT)
            return b"x" * 100

    monkeypatch.setattr(github, "open_stream", lambda url: Broken())
    with pytest.raises(ApplicationError):
        conditions._download("https://releases.nixos.org/nixos/unstable/nixos-x")
    assert list((tmp_path / "packages").iterdir()) == []


# --- marker updates, the tracking table, PR-bound notices -----------------------


async def _open_pr(world):
    await world.run(activities.push_branch, world.req())
    return await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )


@pytest.mark.act
async def test_I02_marker_update_on_open_pr_skips_condition(world, monkeypatch):
    from wfu.models import AttemptEntry

    pr = await _open_pr(world)
    before = dict(world.hub.our_pulls()[0])
    world.upstream_merged(merged=False, state="open")
    monkeypatch.setattr(timing, "EVIDENCE_REUSE_MAX_AGE", timedelta(0))
    upstream = len(world.hub.requests("GET", r"/repos/up/stream/"))
    log = AttemptLog(2, 2, world.base, entries=[AttemptEntry(2, "j2", "ci_red")])
    info = await world.run(activities.open_or_update_pr, KEY, True, log)
    after = world.hub.our_pulls()[0]
    assert info.number == pr.number and not info.draft and not after["draft"]
    assert after["body"] == before["body"]
    assert len(world.hub.requests("POST", r"/requested_reviewers")) == 1
    assert len(world.hub.requests("GET", r"/repos/up/stream/")) == upstream
    record = await world.run(activities.find_record_for_key, KEY)
    assert record.log.attempts == 2 and [e.attempt for e in record.log.entries] == [2]


@pytest.mark.act
async def test_I03_marker_update_keeps_a_draft_pr_draft(world):
    await _open_pr(world)
    await world.run(activities.convert_to_draft, KEY)
    info = await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(2, 2, world.base)
    )
    assert info.draft and world.hub.our_pulls()[0]["draft"]
    assert len(world.hub.requests("POST", r"^/graphql$")) == 1


@pytest.mark.act
async def test_K11_tracking_table_lists_needs_human_omits_ended(world):
    from wfu.models import Phase, RecordComment

    other = TagKey(Condition.CLOSED, "github.com/other/repo/2")
    ended = [
        TagKey(Condition.CLOSED, f"github.com/ended/{p}/1")
        for p in ("done", "gone", "rejected", "took")
    ]
    await world.run(
        activities.write_record, RecordComment(other, Phase.NEEDS_HUMAN, 1, 1)
    )
    for k, phase in zip(
        ended,
        (Phase.DONE, Phase.GONE, Phase.REJECTED, Phase.HUMAN_TOOK_OVER),
        strict=True,
    ):
        # Keys master never had: written directly, past write_record's check.
        await records.put_record(k, record=RecordComment(k, phase, 1, 1))
    await world.run(activities.render_tracking_issue)
    table = world.hub.issues[("owner/repo", 590)]["body"]
    assert f"`{other.key}`" in table
    assert not any(f"`{k.key}`" in table for k in ended)


@pytest.mark.act
@pytest.mark.parametrize("closed", [False, True])
async def test_U08_pr_notice_without_open_pr_dropped(world, closed):
    from wfu.models import CommentKind, CommentRequest

    if closed:
        pr = await _open_pr(world)
        world.hub.pulls[("owner/repo", pr.number)]["state"] = "closed"
    before = len(world.hub.comments)
    for kind in (CommentKind.PARKED, CommentKind.KEY_GONE, CommentKind.INFRA_RERUN):
        await world.run(activities.comment, CommentRequest(KEY, kind, f"n-{kind}"))
    assert len(world.hub.comments) == before
    await world.run(
        activities.comment, CommentRequest(KEY, CommentKind.CLAUDE_AUTH, "a1")
    )
    [record] = world.hub.comments_on(590)
    assert "credentials were refused" in record["body"]
