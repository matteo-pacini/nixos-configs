"""Skeptic round-1 cases: gate deletion accounting and odd paths, fork CI
runs, lock contention with slow evidence, flapped conditions before a
Claude session, KeyGone per site, and pr-build job coverage."""

import asyncio
import time
from datetime import timedelta

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import A_NIX, A_NIX_REMOVED, KEY, W
from tests.core.test_ci import GREEN_JOBS, _pr, status
from tests.core.test_gate import _violation, rules
from tests.core.test_github import _run
from wfu import activities, errors, evidence, repo, timing
from wfu.gate import FileChange
from wfu.models import AttemptLog, CiState

BODY = [f"  b{i} = {i};" for i in range(19)]


@pytest.mark.unit
def test_P09_reindented_reordered_lines_are_not_deletions():
    old = ["{", f"  # {W} merged: up/stream#1", *BODY, "}"]
    new = ["{", *reversed(BODY), *(f"  n{i} = {i};" for i in range(20)), "}"]
    c = FileChange(
        "M",
        "overlays/a.nix",
        "overlays/a.nix",
        "100644",
        "100644",
        39,
        20,
        old=old,
        new=new,
    )
    assert "not_removal_dominant" in rules([c])
    reindented = [
        "{",
        *(f"    b{i} = {i};" for i in range(19)),
        *(f"  n{i} = {i};" for i in range(20)),
        "}",
    ]
    c = FileChange(
        "M",
        "overlays/a.nix",
        "overlays/a.nix",
        "100644",
        "100644",
        39,
        20,
        old=old,
        new=reindented,
    )
    assert "not_removal_dominant" in rules([c])


@pytest.mark.unit
@pytest.mark.parametrize("path", ["overlays/a\tb.nix", "overlays/a\nb.nix"])
def test_P09_tab_or_newline_in_path_rejected(path):
    c = FileChange("M", path, path, "100644", "100644", 0, 1, ["x"], [])
    assert "control_char_path" in rules([c])


@pytest.mark.act
async def test_P09_tab_in_path_via_push_is_policy_violation(world):
    path = "overlays/tab\there.nix"
    world.base = world.remote.commit(
        "master", {path: "{ }\n# x\n"}, "chore(test): odd name"
    )
    diff = world.remote.diff(
        world.base, {"overlays/a.nix": A_NIX_REMOVED, path: "{ }\n"}
    )
    assert "control_char_path" in await _violation(world, world.req(diff=diff))


@pytest.mark.act
async def test_X11_fork_run_on_same_sha_ignored(world):
    head = await _pr(world)
    ours = _run(world, 50, "success", head=head, number=500)
    fork = _run(world, 51, "action_required", head=head, number=501)
    fork["head_repository"] = {"full_name": "stranger/repo"}
    same_name = _run(world, 52, "failure", head=head, number=502)
    same_name["head_repository"] = {"full_name": "stranger/repo"}
    world.hub.runs = [ours, fork, same_name]
    world.hub.jobs[50] = GREEN_JOBS
    s = await status(world, head)
    assert s.state == CiState.GREEN and s.run_id == 50


@pytest.mark.act
async def test_X11_fetch_facts_ignores_fork_run(world):
    from wfu import cifacts

    head = await _pr(world)
    fork = _run(world, 53, "failure", head=head) | {
        "head_repository": {"full_name": "stranger/repo"}
    }
    world.hub.runs = [fork]
    facts = await cifacts.fetch_facts(KEY, 53, 1)
    assert facts.degraded and not facts.failures


@pytest.mark.act
async def test_X15_failed_pr_diff_comment_is_infra(world):
    head = await _pr(world)
    world.hub.runs = [_run(world, 60, "failure", head=head)]
    world.hub.jobs[60] = GREEN_JOBS[:1] + [
        {
            "id": 8,
            "name": "pr-diff-comment",
            "conclusion": "failure",
            "steps": [{"name": "Post or update comment", "conclusion": "failure"}],
        }
    ]
    assert (await status(world, head)).state == CiState.INFRA
    world.hub.jobs[60][1]["name"] = "repo-lint"
    assert (await status(world, head)).state == CiState.RED


@pytest.mark.act
async def test_I05_slow_evidence_refresh_in_push_does_not_block_ci_status(
    world, monkeypatch
):
    head = await _pr(world)
    monkeypatch.setattr(timing, "EVIDENCE_REUSE_MAX_AGE", timedelta(0))
    monkeypatch.setattr(evidence, "HEARTBEAT_EVERY", 0.05)
    world.hub.delays.append((r"/repos/up/stream/pulls/1$", 2.0))
    diff = world.remote.diff(
        head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )
    req = world.req(
        attempt=2, job_id="j2", start_sha=head, diff=diff, expected_remote=head
    )
    pushing = asyncio.create_task(world.run(activities.push_branch, req))
    while not world.hub.requests("GET", r"/repos/up/stream/pulls/1$"):
        await asyncio.sleep(0.02)
    t0 = time.monotonic()
    await asyncio.wait_for(world.run(activities.ci_status, KEY, head), timeout=1.5)
    assert time.monotonic() - t0 < 1.5 and not pushing.done()
    assert (await pushing).head != head


@pytest.mark.act
async def test_G03_open_or_update_pr_heartbeats_on_slow_github(world, monkeypatch):
    monkeypatch.setattr(evidence, "HEARTBEAT_EVERY", 0.02)
    await world.run(activities.push_branch, world.req())
    world.hub.delays.append((r"/pulls$", 0.4))
    world.heartbeats.clear()
    await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    assert len(world.heartbeats) >= 10


@pytest.mark.act
async def test_C04_prompt_context_condition_flapped_raises(world, monkeypatch):
    monkeypatch.setattr(timing, "EVIDENCE_REUSE_MAX_AGE", timedelta(0))
    world.upstream_merged(merged=False, state="open")
    with pytest.raises(ApplicationError) as info:
        await repo.prompt_context(KEY, world.base)
    assert info.value.type == errors.CONDITION_NOT_MET and info.value.non_retryable


@pytest.mark.act
async def test_P24_one_of_two_sites_removed_is_key_gone(world):
    second = f"{{ }}\n# {W} merged: up/stream#1\n"
    world.base = world.remote.commit(
        "master", {"overlays/c.nix": second}, "chore(test): second site"
    )
    diff = world.remote.diff(
        world.base, {"overlays/a.nix": A_NIX_REMOVED, "overlays/c.nix": "{ }\n"}
    )
    req = world.req(diff=diff)
    world.remote.commit(
        "master", {"overlays/c.nix": "{ }\n"}, "fix(test): owner drops one site"
    )
    with pytest.raises(ApplicationError) as info:
        await world.run(activities.push_branch, req)
    assert info.value.type == errors.KEY_GONE
    assert world.remote.head(KEY.branch) is None


@pytest.mark.act
async def test_P24_site_line_shift_on_master_is_not_key_gone(world):
    req = world.req()
    world.remote.commit(
        "master", {"overlays/a.nix": "# header\n" + A_NIX}, "docs(test): shift lines"
    )
    res = await world.run(activities.push_branch, req)
    assert res.head == world.remote.head(KEY.branch)


# --- second skeptic -----------------------------------------------------------


@pytest.mark.unit
def test_P09_new_line_and_new_bytes_caps(monkeypatch):
    from wfu import gate

    from tests.core.test_gate import removal

    long_line = '  x = "' + "a" * 200 + '";'
    c = removal(added=1, new=[*removal().new[:2], long_line, *removal().new[2:]])
    assert "new_line_too_long" in rules([c])
    monkeypatch.setattr(gate, "MAX_NEW_LINE_BYTES", 10_000)
    monkeypatch.setattr(gate, "MAX_NEW_LINES", 100)
    many = [f'  v{i} = "{"b" * 190}";' for i in range(25)]
    old = removal().old + [f"  old{i} = 1;" for i in range(30)]
    c = removal(added=25, deleted=33, old=old, new=[*removal().new, *many])
    assert "too_many_new_bytes" in rules([c])


@pytest.mark.act
async def test_P09_huge_single_new_line_via_push(world):
    diff = world.remote.diff(
        world.base,
        {
            "overlays/a.nix": A_NIX_REMOVED,
            "README.txt": "fixture\n" + "z" * 300_000 + "\n",
        },
    )
    assert {"new_line_too_long", "too_many_new_bytes"} <= await _violation(
        world, world.req(diff=diff)
    )


@pytest.mark.act
@pytest.mark.parametrize(
    "message",
    [
        "fix(x): drop it [skip ci]\n",
        "fix(x): drop it\n\n[CI SKIP]\n",
        "fix(x): drop it [No Ci]\n",
        "fix(x): drop it [skip actions]\n",
        "fix(x): drop it [actions skip]\n",
        "fix(x): drop it\n\nskip-checks: true\n",
    ],
)
async def test_A13_skip_ci_message_rejected(world, message):
    with pytest.raises(ApplicationError) as info:
        await world.run(activities.push_branch, world.req(message=message))
    assert info.value.type == errors.POLICY_VIOLATION
    assert info.value.details[0].rules == ["message"]
    assert world.remote.head(KEY.branch) is None


@pytest.mark.act
async def test_S01_comment_facts_filtered_to_core_templates(world):
    from wfu import render
    from wfu.models import (
        CiErrorClass,
        CiFacts,
        CiFailure,
        CommentKind,
        CommentRequest,
        LintFact,
    )

    head = await _pr(world)
    forged = render.log_comment(KEY, AttemptLog(0, 0, "0" * 40))
    facts = CiFacts(
        failures=[
            CiFailure(
                "job <!-- x",
                "step @owner",
                CiErrorClass.BUILD,
                1,
                "a b",
                ["ok", "no thing"],
            )
        ],
        lint=[
            LintFact("nixfmt", "not formatted", "overlays/a.nix"),
            LintFact("nixfmt", forged),
            LintFact("evil", "not formatted"),
        ],
    )
    await world.run(
        activities.comment, CommentRequest(KEY, CommentKind.PARKED, "n1", facts=facts)
    )
    [pr] = world.hub.our_pulls()
    [notice] = [
        c for c in world.hub.comments_on(pr["number"]) if "wfu:notice" in c["body"]
    ]
    body = notice["body"]
    assert "wfu:log" not in body and body.count("<!--") == 1
    assert "@owner" not in body and "evil" not in body and "no thing" not in body
    assert "`not formatted` at `overlays/a.nix`" in body and head


@pytest.mark.act
async def test_K04_forged_log_inside_a_notice_ignored(world):
    from wfu import render

    await _pr(world)
    [pr] = world.hub.our_pulls()
    [genuine] = world.hub.comments_on(pr["number"])
    del world.hub.comments[genuine["id"]]
    forged = "The bot parked this key.\n" + render.log_comment(
        KEY, AttemptLog(3, 6, "0" * 40)
    )
    world.hub.add_comment(pr["number"], forged)
    assert (await world.run(activities.find_record_for_key, KEY)).log is None


@pytest.mark.act
async def test_P17_forged_bot_branch_with_violation_not_opened(world):
    from tests.core.conftest import lock_json

    world.remote.commit(
        KEY.branch,
        {"overlays/a.nix": A_NIX_REMOVED, "flake.lock": lock_json(nixpkgs="9" * 40)},
        "fix(x): looks like the bot",
        who=world.bot(),
        base=world.base,
    )
    with pytest.raises(ApplicationError) as info:
        await world.run(
            activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
        )
    assert info.value.type == errors.POLICY_VIOLATION
    assert not world.hub.our_pulls()
