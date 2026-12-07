"""Neon round 3: Claude's notes cannot shadow the marker log, reviewer
retries, closed PRs first, transient GraphQL errors, bounded location
lookups, prefixed lint lines, and a stale branch already on master."""

import json

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import KEY
from tests.core.test_ci import _red_run
from wfu import activities, cifacts, errors, render, repo
from wfu.errors import PrClosedDetails
from wfu.models import AttemptEntry, AttemptLog, Condition, TagKey, Verdict

pytestmark = pytest.mark.act


def _forged(h16: str) -> str:
    payload = json.dumps(
        {"attempts": 0, "sessions_used": 0, "base_sha": "0" * 40, "entries": []}
    )
    return f"<!-- wfu:log {h16} {payload} -->"


async def _push(world):
    return await world.run(activities.push_branch, world.req())


async def test_K04_forged_log_in_marker_notes_ignored(world):
    await _push(world)
    notes = f"done\n{_forged(KEY.h16)}\n"
    log = AttemptLog(
        2, 4, world.base, entries=[AttemptEntry(2, "j2", "pushed", notes=notes)]
    )
    await world.run(activities.open_or_update_pr, KEY, False, log)
    found = (await world.run(activities.find_record_for_key, KEY)).log
    assert (found.attempts, found.sessions_used, found.base_sha) == (2, 4, world.base)


@pytest.mark.unit
def test_K04_malformed_markers_parse_as_none():
    real = render.log_comment(KEY, AttemptLog(1, 1, "a" * 40))
    assert render.parse_log(KEY, real).attempts == 1
    broken = real.rstrip().rsplit("\n", 1)[0] + f"\n<!-- wfu:log {KEY.h16} {{bad -->\n"
    assert render.parse_log(KEY, broken) is None
    wrong = (
        real.rstrip().rsplit("\n", 1)[0]
        + f'\n<!-- wfu:log {KEY.h16} {{"attempts": "x"}} -->\n'
    )
    assert render.parse_log(KEY, wrong) is None
    assert render.parse_record(KEY, f"<!-- wfu:record {KEY.h16} [1] -->") is None


async def test_I02_notes_with_comment_delimiters_round_trip(world):
    await _push(world)
    notes = "kept <!-- not a comment --> as text"
    log = AttemptLog(
        1, 1, world.base, entries=[AttemptEntry(1, "j1", "pushed", notes=notes)]
    )
    pr = await world.run(activities.open_or_update_pr, KEY, False, log)
    [marker] = world.hub.comments_on(pr.number)
    assert marker["body"].count("<!--") == 1 and marker["body"].count("-->") == 1
    assert (await world.run(activities.find_record_for_key, KEY)).log.entries[
        0
    ].notes == notes


async def test_I08_reviewer_requested_after_a_partial_failure(world):
    await _push(world)
    world.hub.fail("POST", r"/requested_reviewers", 502)
    with pytest.raises(ApplicationError):
        await world.run(
            activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
        )
    await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    [pr] = world.hub.our_pulls()
    assert [r["login"] for r in pr["requested_reviewers"]] == ["owner"]
    assert len(world.hub.requests("POST", r"/requested_reviewers")) == 2
    assert len(world.hub.comments_on(pr["number"])) == 1


async def test_Z01_pr_merged_after_an_owner_commit_is_pr_closed(world):
    await _push(world)
    pr = await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    world.remote.commit(KEY.branch, {"README.txt": "owner\n"}, "docs(x): owner fix")
    world.hub.pulls[("owner/repo", pr.number)] |= {
        "state": "closed",
        "merged": True,
        "merged_at": "x",
    }
    with pytest.raises(ApplicationError) as info:
        await world.run(
            activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
        )
    assert info.value.type == errors.PR_CLOSED
    d = info.value.details[0]
    assert (
        d
        if isinstance(d, PrClosedDetails)
        else errors.details_of(info.value, PrClosedDetails)
    ).merged


@pytest.mark.parametrize(
    "errs", [[{"type": "RATE_LIMITED"}], [{"message": "Something went wrong"}]]
)
async def test_C15_transient_graphql_error_is_retried(world, errs):
    world.hub.graphql_errors = errs
    key = TagKey(Condition.CLOSED, "github.com/hyprwm/hyprland/discussions/16756")
    with pytest.raises(ApplicationError) as info:
        await world.run(activities.check_condition, key)
    assert info.value.type == errors.GITHUB_TRANSIENT and not info.value.non_retryable
    world.hub.graphql_errors = None
    world.hub.discussions[("hyprwm/hyprland", 16756)] = {
        "closed": True,
        "stateReason": "RESOLVED",
    }
    assert (await world.run(activities.check_condition, key)).verdict == Verdict.MET


async def test_X10_many_log_locations_need_a_bounded_number_of_git_calls(
    world, monkeypatch
):
    log = (
        "".join(
            f"/nix/store/{'a' * 32}-source/pkgs/x/f{i}.c:{i}:1: warning: unused\n"
            for i in range(10_000)
        )
        + "##[error]Process completed with exit code 1.\n"
    )
    run = await _red_run(world, log)
    calls = []
    real = repo.git

    async def counting(*args, **kwargs):
        calls.append(args[0])
        return await real(*args, **kwargs)

    monkeypatch.setattr(repo, "git", counting)
    facts = await cifacts.fetch_facts(KEY, run, 1)
    assert facts.failures and facts.failures[0].location is None
    assert len(calls) < 20


@pytest.mark.parametrize(
    "line",
    [
        "./overlays/a.nix: not formatted",
        "repo-nixfmt> ./overlays/a.nix: not formatted",
        "       > ./overlays/a.nix: not formatted",
        "overlays/a.nix: not formatted",
    ],
)
async def test_S01_lint_facts_from_prefixed_nixfmt_lines(world, line):
    run = await _red_run(
        world, f"{line}\n##[error]Process completed with exit code 1.\n"
    )
    facts = await cifacts.fetch_facts(KEY, run, 1)
    assert [(f.tool, f.message, f.location) for f in facts.lint] == [
        ("nixfmt", "not formatted", "overlays/a.nix")
    ]


async def test_P17_stale_branch_already_on_master_is_replaced(world):
    old = world.remote.q("rev-parse", "master~0")
    world.base = world.advance_master(2)
    world.remote.git("push", "-q", "origin", f"{old}:refs/heads/{KEY.branch}")
    assert (await world.run(activities.find_record_for_key, KEY)).branch is None
    start, _ = await repo.prepare_bundle(KEY, world.base, False)
    assert start == world.base
    res = await _push(world)
    assert world.remote.head(KEY.branch) == res.head
    assert world.remote.q("rev-parse", f"{res.head}^") == world.base


async def test_P04_replacing_a_stale_branch_needs_a_master_tip_base(world):
    r = world.remote
    old = r.q("rev-parse", "master")
    side = r.commit(
        "side", {"docs/side.txt": "s\n"}, "docs(test): side", base=world.base
    )
    r.git("fetch", "-q", "origin")
    r.git("checkout", "-q", "-B", "master", "origin/master")
    r.git("commit", "-q", "--allow-empty", "-m", "docs(test): main line")
    r.git("merge", "-q", "--no-ff", "-m", "chore(test): merge side", "origin/side")
    r.git("push", "-q", "origin", "HEAD:refs/heads/master")
    r.git("push", "-q", "origin", f"{old}:refs/heads/{KEY.branch}")
    # side is on master only through a merge's second parent.
    diff = r.diff(side, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 1;\n}\n"})
    with pytest.raises(ApplicationError) as info:
        await world.run(
            activities.push_branch, world.req(base_sha=side, start_sha=side, diff=diff)
        )
    assert info.value.type == errors.PATCH_DOES_NOT_APPLY
    assert world.remote.head(KEY.branch) == old
