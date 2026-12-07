"""Push and PR rows of design §8.2 on TS2."""

from dataclasses import replace
from datetime import timedelta

import pytest

from wfu import api, errors
from wfu.errors import LintDetails, PolicyDetails, SessionDetails
from wfu.models import (
    BranchInfo,
    CiFacts,
    CiState,
    CiStatus,
    LintFact,
    ParkReason,
    Phase,
    PushResult,
    RecordNote,
    Verdict,
    WfuState,
)
from wfu_harness import Run
from wfu_world import Fail, World, ci, new_key, red, red_first, removed, run_of, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

FACTS = CiFacts(lint=[LintFact("nixfmt", "not formatted", "hosts/a.nix:1:1")])


def lint() -> Fail:
    return Fail(errors.LOCAL_LINT_FAILED, LintDetails(FACTS))


def default_push(w, req):
    return w.push(req)


def lost(w, req):
    w.push(req)
    raise Fail(errors.GITHUB_TRANSIENT).error()


def flap(w, *args):
    w.verdict = Verdict.PENDING
    raise Fail(errors.CONDITION_NOT_MET).error()


async def test_P01_first_push(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert w.pr is not None and not w.pr.draft and w.prs_opened == [100]
        assert w.ref_updates == [w.pr.head_sha] == [state.last_pushed_sha]
        assert w.log is not None and w.log.attempts == 1 and w.log.base_sha == sha(1)
        # The PR open, then marker refreshes at its creation and on entering
        # AWAIT_REVIEW.
        assert (await r.facts()).activities[api.OPEN_OR_UPDATE_PR] == 3


async def test_P02_lost_completion_attempt_1(ts2_env):
    w = World(new_key())
    w.script[api.PUSH_BRANCH] = [lost]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.ref_updates) == 1 and w.calls[api.PUSH_BRANCH] == 2
        assert w.pushes[0] == w.pushes[1]


async def test_P02_lost_completion_attempt_2(ts2_env):
    w = World(new_key(), ci=red_first())
    w.script[api.PUSH_BRANCH] = [default_push, lost]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=30))
        await r.check(Phase.AWAIT_REVIEW)
        assert len(w.ref_updates) == 2 and w.calls[api.PUSH_BRANCH] == 3
        assert w.log is not None and w.log.attempts == 2 and w.prs_opened == [100]


async def test_P03_rerun_with_branch_and_open_pr(ts2_env):
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await r.start()
        before = await r.until(Phase.WAIT_CI, step=timedelta(minutes=1))
        await r.handle().terminate("test: rerun")
        await r.start()
        state = await r.check(Phase.WAIT_CI)
        assert state.attempt == 1 and state.pr == 100
        assert state.wait_ci_started_at == before.wait_ci_started_at
        assert w.prs_opened == [100] and len(w.claude_jobs) == 1


async def test_P04_pr_open_after_can(ts2_env, monkeypatch):
    monkeypatch.setattr("wfu.timing.CAN_TEST_ITERATIONS", 1)
    w = World(new_key())
    w.script[api.CI_STATUS] = [CiStatus(CiState.PENDING)] * 3
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=5))
        await r.check(Phase.AWAIT_REVIEW)
        facts = await r.facts()
        assert facts.activities[api.OPEN_OR_UPDATE_PR] == 3 and w.prs_opened == [100]
        assert facts.continued >= 7


async def test_P05_non_bot_commit_before_push(ts2_env):
    w = World(new_key())

    def edit_while_user_pushes(world, req):
        world.user_push()
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [edit_while_user_pushes]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.HUMAN_TOOK_OVER)
        assert w.ref_updates == [] and w.prs_opened == []


async def test_P06_master_plus_5_between_attempts(ts2_env):
    w = World(new_key(), ci=red_first(behind_by=5))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=timedelta(minutes=1))
        w.advance_master(5)
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=30))
        await r.check(Phase.AWAIT_REVIEW)
        first, second = w.claude_jobs
        assert not second.fresh_base and second.base_sha == first.base_sha == sha(1)
        assert w.pushes[1].start_sha == w.pushes[1].expected_remote == w.ref_updates[0]


async def test_P07_master_plus_30_red_fresh_base(ts2_env):
    w = World(new_key(), ci=red_first(behind_by=30))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=timedelta(minutes=1))
        w.advance_master(30)
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=30))
        await r.check(Phase.AWAIT_REVIEW)
        second = w.claude_jobs[1]
        assert second.fresh_base and second.base_sha == sha(31)
        regen = w.pushes[1]
        assert regen.start_sha == regen.base_sha == sha(31)
        assert regen.expected_remote == w.ref_updates[0]
        assert w.prs_opened == [100] and len(w.ref_updates) == 2


async def test_P08_patch_does_not_apply_before_claude(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(errors.PATCH_DOES_NOT_APPLY, non_retryable=True)]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.PATCH_DOES_NOT_APPLY
        assert (await r.facts()).activities[api.PUSH_BRANCH] == 0


async def test_P08_patch_does_not_apply_at_push(ts2_env):
    w = World(new_key())
    w.script[api.PUSH_BRANCH] = [Fail(errors.PATCH_DOES_NOT_APPLY)]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert (
            state.park_reason == ParkReason.PATCH_DOES_NOT_APPLY and w.ref_updates == []
        )


async def test_P10_lint_fail_then_clean(ts2_env):
    w = World(new_key())
    w.script[api.PUSH_BRANCH] = [lint()]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        await r.check(Phase.AWAIT_REVIEW)
        assert [j.attempt for j in w.claude_jobs] == [1, 2]
        assert w.claude_jobs[1].lint_facts == FACTS
        assert w.log is not None and w.log.attempts == 2 and len(w.ref_updates) == 1


async def test_P11_three_lint_fails_final_push(ts2_env):
    w = World(new_key())

    def final_with_facts(world, req):
        return PushResult(world.push(req).head, FACTS)

    w.script[api.PUSH_BRANCH] = [lint(), lint(), lint(), final_with_facts]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        final = w.pushes[3]
        assert final.final and final.job_id == w.pushes[2].job_id
        assert final.start_sha == final.base_sha
        assert w.pr is not None and w.pr.draft and w.drafts == 0
        assert [c.facts for c in w.comments.values()] == [FACTS]
        assert len(w.claude_jobs) == 3 and len(w.ref_updates) == 1


async def test_P12_final_with_patch_lost(ts2_env):
    w = World(new_key())
    lost_patch = WfuState(w.key, phase=Phase.FINAL, attempt=3, base_sha=sha(1))
    async with Run(ts2_env, w) as r:
        await r.start(lost_patch)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert w.record is not None and w.record.attempts_counted == 3
        assert (await r.facts()).activities[api.PUSH_BRANCH] == 0


async def decided_during_edit(ts2_env, merge: bool) -> None:
    w = World(new_key(), ci=red_first())

    def decide_during_edit(world, req):
        world.merge() if merge else world.close()
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        decide_during_edit,
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        if merge:
            await r.check(Phase.DONE, done=True)
        else:
            await r.until(Phase.REJECTED, step=timedelta(minutes=30))
            await r.check(Phase.REJECTED)
        assert w.calls[api.PUSH_BRANCH] == 1 and len(w.claude_jobs) == 2


async def test_P15_merged_during_edit(ts2_env):
    await decided_during_edit(ts2_env, True)


async def test_P16_closed_during_edit(ts2_env):
    await decided_during_edit(ts2_env, False)


async def test_P17_branch_without_pr_restart(ts2_env):
    w = World(new_key())
    w.branch = BranchInfo(w.key.branch, sha(77), sha(1), True)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.base_sha == sha(1) and state.last_pushed_sha == sha(77)
        assert w.prs_opened == [100] and w.ref_updates == [] and w.claude_jobs == []


async def test_P18_pr_condition_not_met_after_push(ts2_env):
    w = World(new_key())
    w.script[api.OPEN_OR_UPDATE_PR] = [flap]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.WAITING)
        assert len(w.ref_updates) == 1 and w.prs_opened == []
        w.verdict = Verdict.MET
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(hours=13))
        await r.check(Phase.AWAIT_REVIEW)
        assert (
            w.prs_opened == [100]
            and len(w.ref_updates) == 1
            and len(w.claude_jobs) == 1
        )


async def test_P19_push_condition_not_met_attempt_2_with_pr(ts2_env):
    w = World(new_key(), ci=red_first())
    w.script[api.PUSH_BRANCH] = [default_push, flap]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(minutes=30))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_FLAPPED
        assert w.pr is not None and w.pr.draft and len(w.comments) == 1


async def test_P20_policy_violation_attempt_2_with_pr(ts2_env):
    w = World(new_key(), ci=red_first())
    w.script[api.PUSH_BRANCH] = [
        default_push,
        Fail(errors.POLICY_VIOLATION, PolicyDetails(["new_lines"], ["hosts/a.nix"])),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(minutes=30))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.POLICY_VIOLATION
        assert w.pr is not None and w.pr.draft and len(w.comments) == 1
        assert len(w.ref_updates) == 1


async def test_P21_lint_fail_at_2_red_at_3(ts2_env):
    w = World(new_key(), ci=red())
    w.script[api.PUSH_BRANCH] = [default_push, lint(), default_push]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(minutes=30))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert len(w.pushes) == 3 and not any(p.final for p in w.pushes)
        assert w.pr is not None and w.pr.draft and w.pr.head_sha == w.ref_updates[-1]
        assert len(w.ref_updates) == 2 and len(w.claude_jobs) == 3


def lint_thrice_then(final) -> World:
    w = World(new_key())
    w.script[api.PUSH_BRANCH] = [lint(), lint(), lint(), final]
    return w


async def test_P22_final_push_condition_not_met(ts2_env):
    w = lint_thrice_then(flap)
    async with Run(ts2_env, w) as r:
        await r.start()
        # The final patch may have landed: park, never WAITING.
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_FLAPPED
        assert w.record is not None and w.record.note == RecordNote.FINAL_PUSHED
        assert w.ref_updates == [] and w.prs_opened == []


async def test_P22_final_push_policy_violation(ts2_env):
    w = lint_thrice_then(
        Fail(errors.POLICY_VIOLATION, PolicyDetails(["binary"], ["x"]))
    )
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.POLICY_VIOLATION
        assert w.record is not None and w.ref_updates == []


async def test_P22_final_push_lease_rejected(ts2_env):
    w = lint_thrice_then(Fail(errors.LEASE_REJECTED))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.HUMAN_TOOK_OVER)
        assert w.ref_updates == []


async def test_P22_final_push_auth(ts2_env):
    def auth_fails(world, req):
        world.github_ok = False
        raise Fail(errors.GITHUB_AUTH_FAILED).error()

    w = lint_thrice_then(auth_fails)
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.AUTH_PARKED_GITHUB)
        assert state.auth_return_phase == Phase.FINAL
        w.github_ok = True
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert w.pushes[3] == w.pushes[4] and w.pushes[4].final
        assert w.pr is not None and w.pr.draft and len(w.ref_updates) == 1


async def test_P24_tag_removed_during_edit(ts2_env):
    w = World(new_key())

    def owner_removes_tag(world, req):
        world.remove_tag()
        return removed(world, req)

    w.script[api.CLAUDE_EDIT] = [owner_removes_tag]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.WAITING)
        assert state.pending_push is None and w.ref_updates == []
        await r.ff(timedelta(hours=13))
        assert (await r.state()).phase == Phase.WAITING
        w.advance_master()
        await r.check(Phase.GONE, done=True)
        assert w.prs_opened == []


@pytest.mark.parametrize(
    "details",
    [errors.SessionDetails(1), {"unexpected": True}],
    ids=["session_details", "undecodable"],
)
async def test_P08_patch_does_not_apply_with_details(ts2_env, details):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [
        Fail(errors.PATCH_DOES_NOT_APPLY, details, non_retryable=True)
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.PATCH_DOES_NOT_APPLY
        # A SessionDetails the relay appended (the job's sessions so far)
        # counts; an undecodable detail counts none.
        assert state.sessions_used == (1 if isinstance(details, SessionDetails) else 0)


async def test_P11_oversized_lint_fails_push_nothing(ts2_env):
    w = World(new_key())

    def oversized(world, req):
        big = removed(world, req)
        return replace(big, diff="-x\n" * 501)

    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        oversized,
        oversized,
    ]
    w.script[api.PUSH_BRANCH] = [lint(), lint(), lint()]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.ATTEMPTS_EXHAUSTED
        assert len(w.pushes) == 3 and not any(p.final for p in w.pushes)
        assert w.ref_updates == [] and w.prs_opened == []


async def test_P07_fresh_base_then_lint_fail(ts2_env):
    w = World(new_key(), ci=red_first(behind_by=30))
    w.script[api.PUSH_BRANCH] = [default_push, lint()]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=timedelta(minutes=1))
        w.advance_master(30)
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=30))
        await r.check(Phase.AWAIT_REVIEW)
        jobs = [(j.attempt, j.fresh_base, j.base_sha) for j in w.claude_jobs]
        assert jobs == [(1, False, sha(1)), (2, True, sha(31)), (3, True, sha(31))]
        assert w.pushes[2].expected_remote == w.ref_updates[0]
        assert len(w.ref_updates) == 2 and w.prs_opened == [100]


async def test_P22_merged_just_before_final(ts2_env):
    w = World(new_key())
    reds: dict[str, int] = {}

    def red_then_merged_at_3(world, head):
        reds[head] = reds.get(head, 0) + 1
        if len(world.claude_jobs) == 3 and reds[head] == 2:
            world.merge()
        return CiStatus(CiState.RED, run_id=run_of(head))

    w.ci = red_then_merged_at_3
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.DONE, done=True)
        assert len(w.claude_jobs) == 3 and w.drafts == 0 and w.comments == {}
        assert w.records == []


async def test_P19_condition_flap_at_edit_with_pr(ts2_env):
    w = World(new_key(), ci=red_first())
    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        Fail(errors.CONDITION_NOT_MET, non_retryable=True),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=timedelta(minutes=10))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_FLAPPED
        assert w.pr is not None and w.pr.draft and len(w.pushes) == 1


async def test_P22_final_pr_open_condition_not_met(ts2_env):
    w = lint_thrice_then(default_push)

    def flap(world, key, draft, log):
        world.verdict = Verdict.PENDING
        raise Fail(errors.CONDITION_NOT_MET).error()

    w.script[api.OPEN_OR_UPDATE_PR] = [flap]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_FLAPPED
        assert w.record is not None and w.record.note == RecordNote.FINAL_PUSHED
        assert w.record.attempts_counted == 3 and len(w.ref_updates) == 1
        await r.handle().terminate("test: restart")
        w.verdict = Verdict.MET
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert w.prs_opened == [] and len(w.claude_jobs) == 3
