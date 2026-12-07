"""Condition rows of design §8.2 on TS2."""

from datetime import timedelta

import pytest

from wfu import api, errors, timing
from wfu.errors import PolicyDetails
from wfu.models import CiState, Condition, ParkReason, Phase, TagSite, Verdict
from wfu.workflows import Reconcile
from wfu_harness import Run
from wfu_world import Fail, World, ci, cond, new_key

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

H = timedelta(hours=1)


async def test_C01_merged_met_first_poll(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        w.merge()
        await r.check(Phase.DONE, done=True)
        facts = await r.facts()
        assert facts.activities[api.CLAUDE_EDIT] == 1
        # The PR open, then marker refreshes at its creation and on entering
        # AWAIT_REVIEW.
        assert facts.activities[api.OPEN_OR_UPDATE_PR] == 3
        assert w.prs_opened == [100] and len(w.ref_updates) == 1


@pytest.mark.slow
async def test_C02_met_after_30_days(ts2_env):
    w = World(new_key(), verdict=Verdict.PENDING)
    async with Run(ts2_env, w) as r:
        await r.start()
        # One poll per step: see the continue-as-new quirk in wfu_harness.
        for _ in range(55):
            await r.ff(timedelta(hours=13))
        assert (await r.state()).phase == Phase.WAITING
        w.verdict = Verdict.MET
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(hours=13))
        w.merge()
        await r.check(Phase.DONE, done=True)
        facts = await r.facts()
        assert 52 <= facts.activities[api.CHECK_CONDITION] <= 64
        waits = [t for t in facts.timers if t > H]
        assert all(timedelta(hours=11) <= t <= timedelta(hours=13) for t in waits)
        assert len(set(waits)) > 1
        # Five phase boundaries (WAITING → … → DONE); the rest are the
        # server's suggestion inside WAITING.
        assert facts.continued > 5
        assert facts.activities[api.CLAUDE_EDIT] == 1 and w.prs_opened == [100]


async def test_C03_flapping_before_claude(ts2_env):
    w = World(new_key(), verdict=Verdict.PENDING)
    w.script[api.CHECK_CONDITION] = [cond(Verdict.MET)]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.WAITING)
        facts = await r.facts()
        assert facts.activities[api.FIND_RECORD_FOR_KEY] == 1
        assert facts.activities[api.CLAUDE_EDIT] == 0


async def test_C04_flapping_at_push_no_pr(ts2_env):
    w = World(new_key())

    def flap(world, req):
        world.verdict = Verdict.PENDING
        raise Fail(errors.CONDITION_NOT_MET).error()

    w.script[api.PUSH_BRANCH] = [flap]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.check(Phase.WAITING)
        assert w.ref_updates == [] and w.prs_opened == [] and w.records == []
        w.verdict = Verdict.MET
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(hours=13))
        assert [j.attempt for j in w.claude_jobs] == [1, 1]
        assert w.log is not None and w.log.attempts == 1


async def test_C05_merged_but_upstream_closed_unmerged(ts2_env):
    w = World(new_key(), verdict=Verdict.NEEDS_HUMAN, reason="closed_unmerged")
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_NEEDS_HUMAN
        assert w.record is not None and w.claude_jobs == []


@pytest.mark.parametrize("reason", ["not_planned", "duplicate"])
async def test_C07_closed_not_planned_or_duplicate(ts2_env, reason):
    w = World(new_key(Condition.CLOSED), verdict=Verdict.NEEDS_HUMAN, reason=reason)
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_NEEDS_HUMAN
        assert w.record is not None and w.record.phase == Phase.NEEDS_HUMAN
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 0


async def test_C08_ref_not_found(ts2_env):
    w = World(new_key())
    w.script[api.CHECK_CONDITION] = [Fail(errors.REF_NOT_FOUND)]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.REF_NOT_FOUND
        facts = await r.facts()
        assert facts.activities[api.CHECK_CONDITION] == 1
        assert facts.activities[api.CLAUDE_EDIT] == 0


async def test_C09_unstable_until_lock_bump(ts2_env):
    w = World(new_key(Condition.UNSTABLE), verdict=Verdict.PENDING)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.ff(timedelta(days=2))
        assert (await r.state()).phase == Phase.WAITING
        w.verdict = Verdict.MET
        w.advance_master()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(hours=13))
        assert len(w.claude_jobs) == 1 and w.prs_opened == [100]
        await r.check(Phase.AWAIT_REVIEW)


async def test_C16_tag_removed_while_waiting(ts2_env):
    w = World(new_key(), verdict=Verdict.PENDING)
    present = w.sites
    async with Run(ts2_env, w) as r:
        await r.start()
        w.sites = None
        await r.ff(timedelta(hours=13))
        assert (await r.state()).gone_seen_on is not None
        w.sites = present
        await r.ff(timedelta(hours=13))
        state = await r.check(Phase.WAITING)
        assert state.gone_seen_on is None
        w.remove_tag()
        await r.ff(timedelta(hours=13))
        await r.ff(timedelta(hours=13))
        assert (await r.state()).phase == Phase.WAITING, "same SHA twice is not gone"
        w.advance_master()
        await r.check(Phase.GONE, done=True)
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 0


async def test_C17_tag_ref_edited(ts2_env):
    old, new = new_key(), new_key()
    w = World(old, verdict=Verdict.PENDING, other_keys=[new])
    async with Run(ts2_env, w) as r:
        r.extra_ids.append(new.workflow_id)
        await r.start()
        w.remove_tag()
        await r.ff(timedelta(hours=13))
        await r.client.execute_workflow(
            Reconcile.run, id="reconcile-c17", task_queue=api.TASK_QUEUE
        )
        assert w.started == [new]
        w.advance_master()
        await r.check(Phase.GONE, done=True)
        desc = await r.client.get_workflow_handle(new.workflow_id).describe()
        assert desc.typed_search_attributes.get(api.SA_KEY) == new.key


async def test_C18_multi_site_one_left(ts2_env):
    w = World(new_key(), sites=[TagSite("a.nix", 1), TagSite("b.nix", 2)])
    w.script[api.PUSH_BRANCH] = [
        Fail(errors.POLICY_VIOLATION, PolicyDetails(["tag_sites"], ["b.nix"]))
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.POLICY_VIOLATION
        assert w.ref_updates == [] and w.prs_opened == []
        assert (
            w.record is not None and w.record.park_reason == ParkReason.POLICY_VIOLATION
        )


@pytest.mark.parametrize(
    "paths",
    [["secrets/nexus/x.age"], ["hosts/a.nix", ".github/workflows/pr-build.yml"]],
    ids=["all", "one_of_several"],
)
async def test_C19_denied_path_site(ts2_env, paths):
    w = World(new_key(), sites=[TagSite(p, 3) for p in paths])
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.DENIED_PATH
        assert (await r.facts()).activities[api.CLAUDE_EDIT] == 0


async def test_C20_check_fails_for_two_days(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CHECK_CONDITION_RETRY_MAX", timedelta(hours=12))
    w = World(new_key())
    w.broken[api.CHECK_CONDITION] = Fail(errors.GITHUB_TRANSIENT)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.ff(timedelta(days=2, hours=1))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CHECK_FAILED
        assert w.calls[api.CHECK_CONDITION] > 5
        assert (await r.facts()).activities[api.CHECK_CONDITION] == 1


@pytest.mark.slow
async def test_C22_condition_flaps_in_await_review(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW)
        w.verdict = Verdict.PENDING
        await r.ff(timedelta(days=1, hours=1))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_FLAPPED
        assert w.pr is not None and w.pr.draft and w.drafts == 1
        assert [c.park_reason for c in w.comments.values()] == [
            ParkReason.CONDITION_FLAPPED
        ]


@pytest.mark.slow
async def test_C22_condition_flaps_in_wait_ci(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CONDITION_RECHECK", timedelta(hours=1))
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.WAIT_CI, step=timedelta(minutes=1))
        w.verdict = Verdict.PENDING
        await r.ff(timedelta(hours=1, minutes=10))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.CONDITION_FLAPPED
        assert w.pr is not None and w.pr.draft


async def test_C08_ref_not_found_at_edit(ts2_env):
    w = World(new_key())
    w.script[api.CLAUDE_EDIT] = [Fail(errors.REF_NOT_FOUND, non_retryable=True)]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.REF_NOT_FOUND
        assert w.calls[api.CLAUDE_EDIT] == 1 and w.pushes == []


async def test_C04_condition_flap_at_edit_no_pr(ts2_env):
    w = World(new_key())

    def flap(world, req):
        world.verdict = Verdict.PENDING
        raise Fail(errors.CONDITION_NOT_MET, non_retryable=True).error()

    w.script[api.CLAUDE_EDIT] = [flap]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.WAITING)
        assert state.attempt == 0 and w.pushes == [] and w.records == []
        w.verdict = Verdict.MET
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(hours=13))
        assert [j.attempt for j in w.claude_jobs] == [1, 1]
