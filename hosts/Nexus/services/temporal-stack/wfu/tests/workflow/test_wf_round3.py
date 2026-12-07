"""Rows for the third skeptic round on TS2: a partly removed multi-site tag,
park retries while the key is gone, a delayed draft and a restart, sessions
on pre-runner errors, and carried states missing a field."""

from dataclasses import replace
from datetime import timedelta

import pytest
from temporalio import activity

from wfu import api, errors, timing
from wfu.errors import PolicyDetails, SessionDetails
from wfu.models import (
    CiState,
    ParkReason,
    Phase,
    RecordNote,
    RelayHeartbeat,
    TagSite,
    WfuState,
)
from wfu.workflows import Reconcile
from wfu_harness import Run
from wfu_world import Fail, World, ci, new_key, red_first, removed, sha

pytestmark = [pytest.mark.ts2, pytest.mark.asyncio(loop_scope="module")]

M = timedelta(minutes=1)
H = timedelta(hours=1)
_runs = iter(range(1000))


async def restart(r: Run) -> None:
    await r.handle().terminate("test: restart")
    await r.client.execute_workflow(
        Reconcile.run, id=f"reconcile-r3-{next(_runs)}", task_queue=api.TASK_QUEUE
    )
    r.first_run = None
    await r.settle()


async def test_P24_one_site_of_two_removed_with_a_pr(ts2_env):
    w = World(
        new_key(),
        ci=red_first(),
        sites=[TagSite("hosts/a.nix", 1), TagSite("hosts/b.nix", 2)],
    )

    def owner_drops_one_site(world, req):
        outcome = removed(world, req)
        world.sites = [TagSite("hosts/a.nix", 1)]
        world.advance_master()
        return outcome

    w.script[api.CLAUDE_EDIT] = [
        lambda world, req: removed(world, req),
        owner_drops_one_site,
    ]
    # push_branch's KeyGone: a site at base_sha is no longer on master.
    w.script[api.PUSH_BRANCH] = [
        lambda world, req: world.push(req),
        Fail(errors.KEY_GONE),
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=timedelta(minutes=10))
        state = await r.check(Phase.AWAIT_REVIEW)
        jobs = [(j.attempt, j.fresh_base, j.base_sha) for j in w.claude_jobs]
        assert jobs == [(1, False, sha(1)), (2, False, sha(1)), (2, True, sha(2))]
        assert state.sessions_used == 3 and state.base_sha == sha(2)


async def test_U08_gone_park_retries_its_record(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.AWAIT_REVIEW, step=M)
        w.broken[api.WRITE_RECORD] = Fail(errors.GITHUB_TRANSIENT)
        w.remove_tag()
        await r.ff(H)
        w.advance_master()
        await r.ff(H)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.KEY_GONE_PR_OPEN
        assert not state.record_written
        del w.broken[api.WRITE_RECORD]
        w.advance_master()
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.record_written and w.record is not None
        assert w.record.park_reason == ParkReason.KEY_GONE_PR_OPEN


async def test_G08_delayed_draft_then_owner_ready_then_restart(ts2_env):
    w = World(new_key(), ci=ci(CiState.ABNORMAL))
    w.broken[api.CONVERT_TO_DRAFT] = Fail(errors.GITHUB_TRANSIENT)
    async with Run(ts2_env, w) as r:
        await r.start()
        await r.until(Phase.NEEDS_HUMAN, step=M)
        await r.ff(H)
        assert w.record is not None and w.record.note == RecordNote.DRAFT_FAILED
        del w.broken[api.CONVERT_TO_DRAFT]
        await r.ff(timedelta(hours=7))
        assert w.pr is not None and w.pr.draft
        # The record no longer claims the draft failed.
        assert w.record.note is None
        w.ready()
        await restart(r)
        state = await r.check(Phase.NEEDS_HUMAN)
        assert not state.draft_pending
        await r.ff(timedelta(hours=7))
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.watch_only and not w.pr.draft


async def test_A07_pre_runner_error_keeps_earlier_sessions(ts2_env, monkeypatch):
    monkeypatch.setattr(timing, "CLAUDE_EDIT_HEARTBEAT", timedelta(seconds=30))
    w = World(new_key())

    def session_then_retryable(world, req):
        activity.heartbeat(RelayHeartbeat(1, 1, 0))
        raise Fail(errors.RUNNER_FAILED, SessionDetails(1)).error()

    def auth_with_the_jobs_sessions(world, req):
        world.github_ok = False
        raise Fail(errors.GITHUB_AUTH_FAILED, SessionDetails(1)).error()

    w.script[api.CLAUDE_EDIT] = [session_then_retryable, auth_with_the_jobs_sessions]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.until(Phase.AUTH_PARKED_GITHUB, step=M)
        assert state.sessions_used == 1 and state.auth_return_phase == Phase.EDIT
        w.github_ok = True
        await r.ff(timedelta(hours=7))
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.sessions_used == 2


async def test_N04_edit_without_base(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start(WfuState(w.key, phase=Phase.EDIT, attempt=1))
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert (state.attempt, state.base_sha) == (1, sha(1))


async def test_N04_final_without_base(ts2_env):
    w = World(new_key())
    async with Run(ts2_env, w) as r:
        await r.start(WfuState(w.key, phase=Phase.FINAL, attempt=3))
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.attempt == 1 and w.prs_opened == [100]


async def test_N04_wait_ci_without_head(ts2_env):
    w = World(new_key(), ci=ci(CiState.PENDING))
    async with Run(ts2_env, w) as r:
        await r.start()
        clean = await r.until(Phase.WAIT_CI, step=M)
        await r.handle().terminate("test: corrupt")
        w.ci = ci(CiState.GREEN)
        await r.start(replace(clean, last_pushed_sha=None))
        await r.until(Phase.AWAIT_REVIEW, step=M)
        state = await r.check(Phase.AWAIT_REVIEW)
        assert state.last_pushed_sha == w.ref_updates[0]
        assert len(w.claude_jobs) == 1 and w.prs_opened == [100]


async def test_P08_pre_runner_error_with_cores_detail_counts_the_last(ts2_env):
    w = World(new_key())
    # Core's detail first, the relay's session total appended last.
    w.script[api.CLAUDE_EDIT] = [
        Fail(
            errors.PATCH_DOES_NOT_APPLY,
            (PolicyDetails(["base"], ["hosts/a.nix"]), SessionDetails(2)),
            non_retryable=True,
        )
    ]
    async with Run(ts2_env, w) as r:
        await r.start()
        state = await r.check(Phase.NEEDS_HUMAN)
        assert state.park_reason == ParkReason.PATCH_DOES_NOT_APPLY
        assert state.sessions_used == 2
