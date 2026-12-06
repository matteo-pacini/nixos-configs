"""push_branch and open_or_update_pr against a bare remote and the fake hub."""

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import A_NIX, A_NIX_REMOVED, BOT_EMAIL, KEY, MESSAGE
from wfu import activities, errors
from wfu.errors import LintDetails, PolicyDetails, PrClosedDetails
from wfu.models import AttemptLog, PrStatus

pytestmark = pytest.mark.act


async def _push_fails(world, req, kind: str) -> ApplicationError:
    with pytest.raises(ApplicationError) as info:
        await world.run(activities.push_branch, req)
    assert info.value.type == kind, info.value
    return info.value


def details_of(err: ApplicationError, cls):
    """ActivityEnvironment hands back details unconverted."""
    d = err.details[0]
    return d if isinstance(d, cls) else errors.details_of(err, cls)


def _log(world) -> AttemptLog:
    return AttemptLog(attempts=1, sessions_used=1, base_sha=world.base)


async def test_P01_first_push_opens_ready_pr_with_reviewer_and_marker(world):
    res = await world.run(activities.push_branch, world.req())
    head = world.remote.head(KEY.branch)
    assert res.head == head and res.lint_facts is None
    assert (
        world.remote.q("log", "-1", "--format=%ae %ce", head)
        == f"{BOT_EMAIL} {BOT_EMAIL}"
    )
    assert world.remote.show(head, "overlays/a.nix") == A_NIX_REMOVED.strip()
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    assert pr.status == PrStatus.OPEN and not pr.draft and pr.head_sha == head
    [p] = world.hub.our_pulls()
    assert [r["login"] for r in p["requested_reviewers"]] == ["owner"]
    assert "Merging deploys to hosts via the deploy branch." in p["body"]
    assert len(world.hub.comments_on(pr.number)) == 1


async def test_P02_lost_completion_attempt1_returns_same_commit(world):
    req = world.req()
    first = await world.run(activities.push_branch, req)
    updates = world.remote.ref_updates()
    again = await world.run(activities.push_branch, req)
    assert again.head == first.head and world.remote.ref_updates() == updates


async def test_P02_lost_completion_attempt2_returns_same_commit(world):
    one = await world.run(activities.push_branch, world.req())
    diff = world.remote.diff(
        one.head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )
    req = world.req(
        attempt=2,
        job_id="job-2",
        start_sha=one.head,
        diff=diff,
        expected_remote=one.head,
    )
    two = await world.run(activities.push_branch, req)
    updates = world.remote.ref_updates()
    assert (await world.run(activities.push_branch, req)).head == two.head
    assert world.remote.ref_updates() == updates


async def test_I01_push_branch_twice_and_after_partial_failure_one_effect(world):
    req = world.req()
    world.hub.fail("POST", r"/access_tokens", 502)
    with pytest.raises(ApplicationError):
        await world.run(activities.push_branch, req)
    assert world.remote.head(KEY.branch) is None
    await world.run(activities.push_branch, req)
    await world.run(activities.push_branch, req)
    assert world.remote.ref_updates() == 2  # master seed + one branch push


async def test_P05_non_bot_commit_before_push_is_lease_rejected(world):
    one = await world.run(activities.push_branch, world.req())
    world.remote.commit(KEY.branch, {"README.txt": "user\n"}, "docs(test): user fix")
    diff = world.remote.diff(
        one.head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )
    await _push_fails(
        world,
        world.req(attempt=2, start_sha=one.head, diff=diff, expected_remote=one.head),
        errors.LEASE_REJECTED,
    )


async def test_U06_user_push_during_edit_is_lease_rejected(world):
    one = await world.run(activities.push_branch, world.req())
    diff = world.remote.diff(
        one.head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 3;\n}\n"}
    )
    world.remote.commit(
        KEY.branch, {"README.txt": "mid-edit\n"}, "docs(test): user push"
    )
    await _push_fails(
        world,
        world.req(attempt=2, start_sha=one.head, diff=diff, expected_remote=one.head),
        errors.LEASE_REJECTED,
    )


async def test_P06_master_moves_five_attempt2_on_bot_head(world):
    one = await world.run(activities.push_branch, world.req())
    world.advance_master(5)
    diff = world.remote.diff(
        one.head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )
    two = await world.run(
        activities.push_branch,
        world.req(attempt=2, start_sha=one.head, diff=diff, expected_remote=one.head),
    )
    assert world.remote.q("rev-parse", f"{two.head}^") == one.head


async def test_P07_regeneration_on_fresh_base_leases_old_bot_head(world):
    one = await world.run(activities.push_branch, world.req())
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    world.base = world.advance_master(30)
    req = world.req(
        attempt=2, job_id="job-2", start_sha=world.base, expected_remote=one.head
    )
    two = await world.run(activities.push_branch, req)
    assert world.remote.q("rev-parse", f"{two.head}^") == world.base
    assert world.remote.head(KEY.branch) == two.head
    again = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    assert again.number == pr.number and len(world.hub.our_pulls()) == 1


async def test_P07_ci_status_reports_behind_by(world):
    await world.run(activities.push_branch, world.req())
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    world.advance_master(30)
    status = await world.run(activities.ci_status, KEY, pr.head_sha)
    assert status.behind_by == 30


async def test_P08_foreign_start_sha_does_not_apply(world):
    other = world.remote.commit(
        "side", {"README.txt": "side\n"}, "docs(test): side", base=world.base
    )
    diff = world.remote.diff(other, {"overlays/a.nix": A_NIX_REMOVED})
    await _push_fails(
        world, world.req(start_sha=other, diff=diff), errors.PATCH_DOES_NOT_APPLY
    )
    assert world.remote.head(KEY.branch) is None


async def test_P08_patch_for_other_content_does_not_apply(world):
    diff = world.remote.diff(world.base, {"overlays/a.nix": A_NIX_REMOVED}).replace(
        "bar = 1", "bar = 9"
    )
    await _push_fails(world, world.req(diff=diff), errors.PATCH_DOES_NOT_APPLY)


async def test_C04_condition_flaps_at_push_no_ref_no_pr(world):
    world.upstream_merged(merged=False, state="open")
    await _push_fails(world, world.req(), errors.CONDITION_NOT_MET)
    assert world.remote.head(KEY.branch) is None and not world.hub.our_pulls()


async def test_C21_stale_evidence_refreshed_at_push(world, monkeypatch):
    from datetime import timedelta

    from wfu import evidence, timing

    await world.run(activities.check_condition, KEY)
    calls = len(world.hub.requests("GET", r"/repos/up/stream/pulls/1"))
    monkeypatch.setattr(timing, "EVIDENCE_REUSE_MAX_AGE", timedelta(seconds=0))
    monkeypatch.setattr(evidence, "HEARTBEAT_EVERY", 0.01)
    world.hub.delays.append((r"/repos/up/stream/pulls/1$", 0.3))
    world.heartbeats.clear()
    await world.run(activities.push_branch, world.req())
    assert len(world.hub.requests("GET", r"/repos/up/stream/pulls/1")) == calls + 1
    assert world.remote.head(KEY.branch)
    assert len(world.heartbeats) >= 5  # beats while the slow refresh runs


async def test_P17_branch_without_pr_is_adopted_and_pr_opened(world):
    await world.run(activities.push_branch, world.req())
    record = await world.run(activities.find_record_for_key, KEY)
    assert record.pr is None and record.branch and record.branch.bot_only
    assert record.branch.base_sha == world.base
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    assert pr.head_sha == record.branch.head_sha
    assert world.remote.q("for-each-ref", "refs/heads").count("wait-for/") == 1


async def test_P18_open_pr_condition_not_met_after_push(world):
    await world.run(activities.push_branch, world.req())
    world.upstream_merged(merged=False, state="open")
    from datetime import timedelta

    from wfu import timing

    timing_reuse = timing.EVIDENCE_REUSE_MAX_AGE
    try:
        timing.EVIDENCE_REUSE_MAX_AGE = timedelta(0)
        with pytest.raises(ApplicationError) as info:
            await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    finally:
        timing.EVIDENCE_REUSE_MAX_AGE = timing_reuse
    assert info.value.type == errors.CONDITION_NOT_MET
    assert not world.hub.our_pulls() and world.remote.head(KEY.branch)


async def test_P20_policy_violation_cumulative_at_attempt2(world):
    one = await world.run(activities.push_branch, world.req())
    big = A_NIX_REMOVED.replace(
        "  bar = 1;\n", "".join(f"  v{i} = {i};\n" for i in range(25))
    )
    diff = world.remote.diff(one.head, {"overlays/a.nix": big})
    err = await _push_fails(
        world,
        world.req(attempt=2, start_sha=one.head, diff=diff, expected_remote=one.head),
        errors.POLICY_VIOLATION,
    )
    assert "too_many_new_lines" in details_of(err, PolicyDetails).rules
    assert world.remote.head(KEY.branch) == one.head


async def test_P22_final_push_errors(world, monkeypatch):
    from datetime import timedelta

    from wfu import timing

    monkeypatch.setattr(timing, "EVIDENCE_REUSE_MAX_AGE", timedelta(0))
    world.upstream_merged(merged=False, state="open")
    await _push_fails(world, world.req(final=True), errors.CONDITION_NOT_MET)
    world.upstream_merged()
    bad = world.remote.diff(
        world.base, {"overlays/a.nix": A_NIX_REMOVED, "flake.lock": "{}\n"}
    )
    await _push_fails(
        world, world.req(final=True, diff=bad, job_id="j2"), errors.POLICY_VIOLATION
    )


async def test_P22_final_push_lease_rejected(world):
    one = await world.run(activities.push_branch, world.req())
    world.remote.commit(KEY.branch, {"README.txt": "user\n"}, "docs(test): user")
    diff = world.remote.diff(
        one.head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )
    await _push_fails(
        world,
        world.req(final=True, start_sha=one.head, diff=diff, expected_remote=one.head),
        errors.LEASE_REJECTED,
    )


async def test_P11_final_push_records_lint_facts_and_opens_draft(world):
    unformatted = "{ pkgs, ... }:\n{\n  bar   =   1;\n}\n"
    req = world.req(diff=world.remote.diff(world.base, {"overlays/a.nix": unformatted}))
    err = await _push_fails(world, req, errors.LOCAL_LINT_FAILED)
    assert [f.tool for f in details_of(err, LintDetails).facts.lint] == ["nixfmt"]
    res = await world.run(activities.push_branch, world.req(diff=req.diff, final=True))
    assert res.lint_facts and res.lint_facts.lint[0].location == "overlays/a.nix"
    pr = await world.run(activities.open_or_update_pr, KEY, True, _log(world))
    assert pr.draft


async def test_P11_commit_subject_lint_from_masters_commits_sh(world):
    err = await _push_fails(
        world, world.req(message="drop the pin\n"), errors.LOCAL_LINT_FAILED
    )
    assert details_of(err, LintDetails).facts.lint[0].tool == "commits.sh"


async def test_P23_base_too_far_behind_rejected(world, monkeypatch):
    from wfu import timing

    monkeypatch.setattr(timing, "BASE_MAX_BEHIND", 3)
    world.advance_master(4)
    await _push_fails(world, world.req(), errors.PATCH_DOES_NOT_APPLY)


async def test_P23_fresh_base_boundaries_behind_by_20_and_21(world):
    await world.run(activities.push_branch, world.req())
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    world.advance_master(20)
    assert (await world.run(activities.ci_status, KEY, pr.head_sha)).behind_by == 20
    world.advance_master(1)
    assert (await world.run(activities.ci_status, KEY, pr.head_sha)).behind_by == 21


async def test_P24_tag_removed_from_master_is_key_gone(world):
    req = world.req()
    world.remote.commit(
        "master", {"overlays/a.nix": A_NIX_REMOVED}, "fix(overlays): owner removed it"
    )
    await _push_fails(world, req, errors.KEY_GONE)
    assert world.remote.head(KEY.branch) is None


async def test_Z01_branch_deleted_after_merge_is_pr_closed(world):
    one = await world.run(activities.push_branch, world.req())
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    diff = world.remote.diff(
        one.head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )
    world.hub.pulls[("owner/repo", pr.number)] |= {
        "state": "closed",
        "merged": True,
        "merged_at": "x",
    }
    world.remote.delete(KEY.branch)
    err = await _push_fails(
        world,
        world.req(attempt=2, start_sha=one.head, diff=diff, expected_remote=one.head),
        errors.PR_CLOSED,
    )
    assert details_of(err, PrClosedDetails).merged
    assert world.remote.head(KEY.branch) is None


async def test_Z01_branch_deleted_after_close_is_pr_closed_unmerged(world):
    await world.run(activities.push_branch, world.req())
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    world.hub.pulls[("owner/repo", pr.number)] |= {"state": "closed"}
    world.remote.delete(KEY.branch)
    err = await _push_fails(world, world.req(job_id="j9"), errors.PR_CLOSED)
    assert not details_of(err, PrClosedDetails).merged


async def test_G10_auth_fail_inside_push_then_same_commit(world):
    req = world.req()
    world.hub.installation_ok = False
    await _push_fails(world, req, errors.GITHUB_AUTH_FAILED)
    world.hub.installation_ok = True
    res = await world.run(activities.push_branch, req)
    assert res.head == world.remote.head(KEY.branch)
    assert world.remote.ref_updates() == 2


async def test_P13_pr_create_race_422_gives_one_pr(world):
    res = await world.run(activities.push_branch, world.req())
    # Another create lands between our listing and our POST.
    world.hub.add_pull(KEY.branch, res.head)
    world.hub.fail("GET", r"/pulls$", 200, body=[], times=2)
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    assert world.hub.requests("POST", r"/pulls$")
    assert (
        len(world.hub.our_pulls()) == 1
        and pr.number == world.hub.our_pulls()[0]["number"]
    )


async def test_I02_open_or_update_pr_twice_one_pr_one_marker(world):
    await world.run(activities.push_branch, world.req())
    world.hub.fail("POST", r"/issues/\d+/comments", 502)
    with pytest.raises(ApplicationError):
        await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    a = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    b = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    assert a.number == b.number and len(world.hub.our_pulls()) == 1
    assert len(world.hub.comments_on(a.number)) == 1


async def test_I08_reviewer_requested_once(world):
    await world.run(activities.push_branch, world.req())
    for _ in range(3):
        await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    assert len(world.hub.requests("POST", r"/requested_reviewers")) == 1


async def test_G09_reviewer_422_not_fatal(world):
    await world.run(activities.push_branch, world.req())
    world.hub.fail("POST", r"/requested_reviewers", 422)
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    assert len(world.hub.comments_on(pr.number)) == 1


async def test_I04_convert_to_draft_twice_one_mutation(world):
    await world.run(activities.push_branch, world.req())
    await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    await world.run(activities.convert_to_draft, KEY)
    await world.run(activities.convert_to_draft, KEY)
    assert world.hub.our_pulls()[0]["draft"]
    assert len(world.hub.requests("POST", r"^/graphql$")) == 1


async def test_I02_marker_log_updated_not_duplicated(world):
    await world.run(activities.push_branch, world.req())
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    log2 = AttemptLog(attempts=2, sessions_used=3, base_sha=world.base)
    await world.run(activities.open_or_update_pr, KEY, False, log2)
    record = await world.run(activities.find_record_for_key, KEY)
    assert record.log == log2 and record.pr.number == pr.number
    assert len(world.hub.comments_on(pr.number)) == 1


async def test_P14_pushed_pr_body_passes_commits_sh(world):
    await world.run(activities.push_branch, world.req())
    pr = await world.run(activities.open_or_update_pr, KEY, False, _log(world))
    body = world.hub.our_pulls()[0]["body"]
    assert "`github.com/up/stream/1`" in body and pr.number
    assert A_NIX not in body and MESSAGE.splitlines()[0] not in body


async def test_I02_open_or_update_pr_keeps_earlier_entries(world):
    from wfu.models import AttemptEntry

    await world.run(activities.push_branch, world.req())
    first = AttemptLog(1, 1, world.base, entries=[AttemptEntry(1, "j1", "pushed")])
    pr = await world.run(activities.open_or_update_pr, KEY, False, first)
    second = AttemptLog(2, 2, world.base, entries=[AttemptEntry(2, "j2", "ci_red")])
    await world.run(activities.open_or_update_pr, KEY, False, second)
    log = (await world.run(activities.find_record_for_key, KEY)).log
    assert [e.attempt for e in log.entries] == [1, 2] and log.attempts == 2
    assert len(world.hub.comments_on(pr.number)) == 1
