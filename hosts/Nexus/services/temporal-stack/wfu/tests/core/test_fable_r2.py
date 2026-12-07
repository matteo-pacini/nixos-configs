"""Second skeptic, round 2: commit-message lints, infra detection, git
process hygiene, unknown keys, probe permissions, per-control push tests,
committer-only takeovers, unstable guards, attempt notes and the denied
list."""

import asyncio
import os
import shutil
import time
from pathlib import Path

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import A_NIX_REMOVED, BOT_EMAIL, KEY
from tests.core.test_gate import removal, rules
from tests.fakes import fakegit
from tests.fakes.gitremote import OWNER
from wfu import activities, cifacts, errors, policy, push, render, repo
from wfu.errors import LintDetails
from wfu.models import (
    AttemptEntry,
    AttemptLog,
    CiErrorClass,
    CommentKind,
    CommentRequest,
    Condition,
    Phase,
    RecordComment,
    TagKey,
    Verdict,
)

pytestmark = pytest.mark.act


async def _fails(world, fn, *args) -> ApplicationError:
    with pytest.raises(ApplicationError) as info:
        await world.run(fn, *args)
    return info.value


def _lint(err: ApplicationError) -> list[str]:
    d = err.details[0]
    d = d if isinstance(d, LintDetails) else errors.details_of(err, LintDetails)
    return [f.message for f in d.facts.lint]


# --- F-01 ------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("body", "fact"),
    [
        ("Fixes #590", push.MESSAGE_CLOSES),
        ("closes owner/repo#1", push.MESSAGE_CLOSES),
        ("Resolved: https://github.com/a/b/issues/3", push.MESSAGE_CLOSES),
        ("cc @octocat", push.MESSAGE_MENTION),
    ],
)
async def test_P14_message_closing_keyword_or_mention_rejected(world, body, fact):
    err = await _fails(
        world, activities.push_branch, world.req(message=f"fix(x): drop\n\n{body}\n")
    )
    assert err.type == errors.LOCAL_LINT_FAILED and fact in _lint(err)
    assert fact in push.LINT_MESSAGES
    assert world.remote.head(KEY.branch) is None


async def test_A13_message_with_upstream_url_in_backticks_accepted(world):
    msg = "fix(x): drop\n\nUpstream `https://github.com/up/stream/pull/1` is merged.\n"
    assert (await world.run(activities.push_branch, world.req(message=msg))).head


# --- F-02 ------------------------------------------------------------------------

BUILD_LOG = (
    "these 504 derivations will be built:\n"
    "  /nix/store/aaaa-foo.drv\n"
    "error: builder for '/nix/store/aaaa-foo.drv' failed with exit code 1\n"
    "##[error]Process completed with exit code 1.\n"
)


@pytest.mark.unit
def test_X10_bare_504_count_is_not_infra():
    job = {"name": "pr-build (Nexus)", "conclusion": "failure"}
    assert (
        cifacts.classify(job, "Build new configuration", BUILD_LOG)
        == CiErrorClass.BUILD
    )


@pytest.mark.unit
def test_S01_transient_only_in_the_failed_steps_tail():
    job = {"name": "pr-build (Nexus)", "conclusion": "failure"}
    tail = "error: unable to download: HTTP error 503\n##[error]Process completed with exit code 1.\n"
    assert cifacts.classify(job, "Build new configuration", tail) == CiErrorClass.INFRA
    early = (
        "curl: (22) The requested URL returned error: 502\n" + "x\n" * 50 + BUILD_LOG
    )
    assert cifacts.classify(job, "Build new configuration", early) == CiErrorClass.BUILD


# --- F-06 ------------------------------------------------------------------------


def _git_children(marker: str) -> list[str]:
    found = []
    for proc in Path("/proc").iterdir():
        try:
            cmd = (
                (proc / "cmdline")
                .read_bytes()
                .replace(b"\0", b" ")
                .decode(errors="replace")
            )
        except OSError:
            continue
        if marker in cmd:
            found.append(cmd)
    return found


async def test_G03_cancelled_git_leaves_no_child(world, monkeypatch):
    marker = f"stall-{os.getpid()}-{time.monotonic_ns()}"
    monkeypatch.setenv(
        "WFU_GIT_URL", f"http://127.0.0.1:{world.hub.port}/gitsrv/{marker}.git"
    )
    world.hub.delays.append((marker, 30))

    async def fetch():
        async with repo.locked():
            await repo.fetch()

    task = asyncio.create_task(fetch())
    for _ in range(100):
        await asyncio.sleep(0.05)
        if _git_children(marker):
            break
    assert _git_children(marker)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    await asyncio.sleep(0.2)
    assert _git_children(marker) == []


async def test_G03_stalled_remote_times_out(world, monkeypatch):
    monkeypatch.setattr(repo, "LOW_SPEED_TIME", 1)
    monkeypatch.setenv(
        "WFU_GIT_URL", f"http://127.0.0.1:{world.hub.port}/gitsrv/slow.git"
    )
    world.hub.delays.append(("slow", 30))
    t0 = time.monotonic()
    with pytest.raises(repo.GitError):
        async with repo.locked():
            await repo.fetch()
    assert time.monotonic() - t0 < 15


# --- F-09 ------------------------------------------------------------------------


async def test_K04_record_for_a_key_unknown_to_master_and_github_refused(world):
    stranger = TagKey(Condition.CLOSED, "github.com/nobody/nothing/1")
    err = await _fails(
        world, activities.write_record, RecordComment(stranger, Phase.NEEDS_HUMAN, 1, 1)
    )
    assert err.type == errors.KEY_GONE and err.non_retryable
    err = await _fails(
        world,
        activities.comment,
        CommentRequest(stranger, CommentKind.CLAUDE_AUTH, "a1"),
    )
    assert err.type == errors.KEY_GONE
    assert world.hub.comments_on(590) == []


async def test_K04_gone_key_with_a_record_still_writes(world):
    await world.run(
        activities.write_record, RecordComment(KEY, Phase.NEEDS_HUMAN, 1, 1)
    )
    world.remote.commit(
        "master", {"overlays/a.nix": A_NIX_REMOVED}, "fix(x): owner removed it"
    )
    await world.run(activities.write_record, RecordComment(KEY, Phase.GONE, 1, 1))
    assert (
        await world.run(activities.find_record_for_key, KEY)
    ).record.phase == Phase.GONE


# --- F-11 ------------------------------------------------------------------------


async def test_G04_probe_fails_while_the_app_lacks_a_permission(world):
    world.hub.app_permissions["contents"] = "read"
    assert (
        await _fails(world, activities.probe_github)
    ).type == errors.GITHUB_AUTH_FAILED
    world.hub.app_permissions["contents"] = "write"
    await world.run(activities.probe_github)


# --- T-01: one test per push control -------------------------------------------


async def test_S02_tripwire_in_commit_message_via_push(world):
    msg = "fix(x): drop\n\nthe build now sets sandbox = false\n"
    err = await _fails(world, activities.push_branch, world.req(message=msg))
    assert err.type == errors.POLICY_VIOLATION and err.details[0].rules == ["tripwire"]
    assert world.remote.head(KEY.branch) is None


async def test_P04_new_branch_base_must_be_a_master_tip(world):
    r = world.remote
    side = r.commit(
        "side", {"docs/side.txt": "s\n"}, "docs(test): side", base=world.base
    )
    r.git("fetch", "-q", "origin")
    r.git("checkout", "-q", "-B", "master", "origin/master")
    r.git("commit", "-q", "--allow-empty", "-m", "docs(test): main line")
    r.git("merge", "-q", "--no-ff", "-m", "chore(test): merge side", "origin/side")
    r.git("push", "-q", "origin", "HEAD:refs/heads/master")
    # side is on master, but only through a merge's second parent.
    diff = r.diff(side, {"overlays/a.nix": A_NIX_REMOVED})
    err = await _fails(
        world,
        activities.push_branch,
        world.req(base_sha=side, start_sha=side, diff=diff),
    )
    assert err.type == errors.PATCH_DOES_NOT_APPLY
    assert world.remote.head(KEY.branch) is None


@pytest.mark.parametrize("bad", ["\u202e", "\x07", "\u2066"])
async def test_P09_control_or_bidi_in_message_rejected(world, bad):
    err = await _fails(
        world, activities.push_branch, world.req(message=f"fix(x): drop{bad}it\n")
    )
    assert err.type == errors.POLICY_VIOLATION and err.details[0].rules == ["message"]


async def test_S03_credentials_env_not_passed_to_git_or_tools(
    world, monkeypatch, tmp_path
):
    req = world.req()  # the test's own git runs before the fakes go in
    monkeypatch.setenv("GITHUB_TOKEN", "sekrit")
    bindir, logdir = fakegit.install(tmp_path)
    nixfmt_log = tmp_path / "nixfmt.env"
    wrapper = bindir / "nixfmt"
    wrapper.write_text(
        f'#!{shutil.which("bash")}\nenv -0 > {nixfmt_log}\nexec {shutil.which("nixfmt")} "$@"\n'
    )
    wrapper.chmod(0o755)
    monkeypatch.setenv("PATH", f"{bindir}:{os.environ['PATH']}")
    await world.run(activities.push_branch, req)
    envs = [env for _, env in fakegit.calls(logdir)]
    envs.append(
        dict(
            kv.split("=", 1)
            for kv in nixfmt_log.read_bytes().decode().split("\0")
            if "=" in kv
        )
    )
    assert len(envs) > 2
    for env in envs:
        assert not any(k.startswith(("CREDENTIALS_DIRECTORY", "GITHUB_")) for k in env)
    assert any(
        args[:1] == ["log"] for args, _ in fakegit.calls(logdir)
    )  # commits.sh ran git


# --- T-03: committer-only takeover ------------------------------------------------


async def test_U07_committer_only_takeover_in_pr_state(world):
    await world.run(activities.push_branch, world.req())
    pr = await world.run(
        activities.open_or_update_pr, KEY, False, AttemptLog(1, 1, world.base)
    )
    bot = {"email": BOT_EMAIL}
    world.hub.pr_commits[pr.number] = [
        {"commit": {"author": bot, "committer": {"email": OWNER[1]}}}
    ]
    assert (await world.run(activities.pr_state, KEY)).non_bot_commit


async def test_P05_committer_only_takeover_in_push(world):
    one = await world.run(activities.push_branch, world.req())
    world.remote.commit(
        KEY.branch,
        {"README.txt": "amended\n"},
        "docs(x): amend",
        who=world.bot(),
        committer=OWNER,
    )
    diff = world.remote.diff(
        one.head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )
    err = await _fails(
        world,
        activities.push_branch,
        world.req(attempt=2, start_sha=one.head, diff=diff, expected_remote=one.head),
    )
    assert err.type == errors.LEASE_REJECTED


# --- T-04 ------------------------------------------------------------------------


@pytest.mark.parametrize(
    "ref", ["github.com/other/repo/5", f"github.com/other/repo/commit/{'c' * 40}"]
)
async def test_C09_C10_unstable_outside_nixpkgs_needs_human(world, ref):
    r = await world.run(activities.check_condition, TagKey(Condition.UNSTABLE, ref))
    assert r.verdict == Verdict.NEEDS_HUMAN and r.reason == "unsupported_ref"
    assert not world.hub.requests("GET", r"/repos/other/repo/")


# --- F-07 ------------------------------------------------------------------------


async def test_I02_marker_shows_attempt_notes_neutralised(world):
    await world.run(activities.push_branch, world.req())
    notes = "Removed the pin.\nAsk @owner, see https://evil.example `x`" + "y" * 2000
    log = AttemptLog(
        1, 1, world.base, entries=[AttemptEntry(1, "j1", "pushed", notes=notes)]
    )
    pr = await world.run(activities.open_or_update_pr, KEY, False, log)
    [marker] = world.hub.comments_on(pr.number)
    shown = marker["body"].split("<!-- wfu:log")[0]
    assert "> `Removed the pin.`" in shown
    assert "@owner" not in shown and "https://evil" not in shown
    assert shown.count("y") <= render.MAX_NOTES
    assert (await world.run(activities.find_record_for_key, KEY)).log.entries[
        0
    ].notes == notes


# --- F-10 ------------------------------------------------------------------------


def _sample(pattern: str) -> str:
    return pattern.replace("**/", "x/").replace("/**", "/f.nix").replace("*", "f")


@pytest.mark.unit
@pytest.mark.parametrize("pattern", policy.DENIED)
def test_P09_every_denied_pattern_rejected_by_the_gate(pattern):
    path = _sample(pattern)
    assert "denied_path" in rules([removal(), removal(path=path, old_path=path)])


@pytest.mark.unit
def test_P09_denied_list_has_caddy_and_nexus_secrets():
    assert {"hosts/Nexus/services/caddy.nix", "hosts/Nexus/secrets.nix"} <= set(
        policy.DENIED
    )
