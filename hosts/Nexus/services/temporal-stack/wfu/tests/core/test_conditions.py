"""check_condition against the fake upstream hosts (design §2.3)."""

import json

import brotli
import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import KEY, LOCK_MASTER, LOCK_NIXPKGS
from wfu import activities, errors
from wfu.models import Condition, TagKey, Verdict

pytestmark = pytest.mark.act


async def check(world, key: TagKey):
    return await world.run(activities.check_condition, key)


async def test_C05_merged_but_upstream_closed_unmerged_needs_human(world):
    world.upstream_merged(merged=False, state="closed")
    r = await check(world, KEY)
    assert r.verdict == Verdict.NEEDS_HUMAN and r.reason == "closed_unmerged"


async def test_C01_merged_met_with_merge_sha(world):
    r = await check(world, KEY)
    assert r.verdict == Verdict.MET and r.evidence.merge_sha == "a" * 40


async def test_C06_closed_completed_met(world):
    world.hub.issues[("x/y", 3)] = {
        "number": 3,
        "state": "closed",
        "state_reason": "completed",
    }
    r = await check(world, TagKey(Condition.CLOSED, "github.com/x/y/3"))
    assert r.verdict == Verdict.MET and r.evidence.state_reason == "completed"


@pytest.mark.parametrize("reason", ["not_planned", "duplicate"])
async def test_C07_closed_not_planned_or_duplicate_needs_human(world, reason):
    world.hub.issues[("x/y", 3)] = {
        "number": 3,
        "state": "closed",
        "state_reason": reason,
    }
    r = await check(world, TagKey(Condition.CLOSED, "github.com/x/y/3"))
    assert r.verdict == Verdict.NEEDS_HUMAN and r.reason == reason


async def test_C08_ref_not_found(world):
    with pytest.raises(ApplicationError) as info:
        await check(world, TagKey(Condition.CLOSED, "github.com/x/y/404"))
    assert info.value.type == errors.REF_NOT_FOUND and info.value.non_retryable


def _nixpkgs_pr(world, n: int, sha: str) -> None:
    world.hub.issues[("nixos/nixpkgs", n)] = {
        "number": n,
        "state": "closed",
        "pull_request": {},
    }
    world.hub.pulls[("nixos/nixpkgs", n)] = {
        "number": n,
        "state": "closed",
        "merged": True,
        "merge_commit_sha": sha,
        "head": {"sha": "0" * 40},
    }


async def test_C09_unstable_pending_until_lock_bump(world):
    sha = "c" * 40
    _nixpkgs_pr(world, 5, sha)
    world.hub.compare[(sha, LOCK_NIXPKGS)] = "behind"
    key = TagKey(Condition.UNSTABLE, "github.com/nixos/nixpkgs/5")
    assert (await check(world, key)).verdict == Verdict.PENDING
    from tests.core.conftest import lock_json

    bumped = "3" * 40
    world.remote.commit(
        "master", {"flake.lock": lock_json(nixpkgs=bumped)}, "chore(flake): bump"
    )
    world.hub.compare[(sha, bumped)] = "ahead"
    r = await check(world, key)
    assert r.verdict == Verdict.MET and r.evidence.lock.nixpkgs == bumped


async def test_C10_unstable_staging_pr_met_only_when_ahead(world):
    sha = "d" * 40
    _nixpkgs_pr(world, 6, sha)
    world.hub.compare[(sha, LOCK_NIXPKGS)] = "diverged"
    key = TagKey(Condition.UNSTABLE, "github.com/nixos/nixpkgs/6")
    assert (await check(world, key)).verdict == Verdict.PENDING
    world.hub.compare[(sha, LOCK_NIXPKGS)] = "identical"
    import os
    from pathlib import Path

    (Path(os.environ["WFU_STATE_DIR"]) / "evidence" / f"{key.h16}.json").unlink()
    assert (await check(world, key)).verdict == Verdict.MET


def _packages(world, versions: dict[str, str]) -> None:
    pkgs = {
        k: {"name": f"{k}-{v}", "pname": k, "version": v} for k, v in versions.items()
    }
    pkgs |= {f"filler{i}": {"version": "1"} for i in range(2000)}
    world.hub.packages_br = brotli.compress(
        json.dumps({"version": 2, "packages": pkgs}).encode()
    )
    world.hub.channel_rev = LOCK_NIXPKGS


def _by_name(world, attr: str, version: str) -> None:
    path = f"pkgs/by-name/{attr[:2]}/{attr}/package.nix"
    world.hub.contents[(path, LOCK_MASTER)] = (
        f'{{ stdenv }}:\nstdenv.mkDerivation {{\n  pname = "{attr}";\n  version = "{version}";\n}}\n'
    )


@pytest.mark.parametrize(
    ("locked", "master", "wanted", "verdict"),
    [
        ("0.1.21", "0.1.20", "0.1.21", Verdict.PENDING),
        ("0.1.22", "0.1.23", "0.1.21", Verdict.MET),
        ("0.1.21", "0.1.21", "0.1.21", Verdict.MET),
        ("0.1.21pre1", "0.1.21", "0.1.21", Verdict.PENDING),
    ],
)
async def test_C11_version_combinations(world, locked, master, wanted, verdict):
    _packages(world, {"herdr-core": locked})
    _by_name(world, "herdr-core", master)
    r = await check(world, TagKey(Condition.VERSION, f"herdr-core>={wanted}"))
    assert r.verdict == verdict
    assert (r.evidence.version_locked, r.evidence.version_master) == (locked, master)


async def test_C12_version_dotted_attr_unresolvable(world):
    _packages(world, {"python314Packages.temporalio": "1.36.1"})
    r = await check(world, TagKey(Condition.VERSION, "python3Packages.temporalio>=1.0"))
    assert r.verdict == Verdict.NEEDS_HUMAN and r.reason == "unresolvable"


async def test_C12_version_unresolvable_needs_human(world):
    _packages(world, {})
    _by_name(world, "nothere", "1")
    r = await check(world, TagKey(Condition.VERSION, "nothere>=1"))
    assert r.verdict == Verdict.NEEDS_HUMAN and r.reason == "unresolvable"


async def test_C12_version_lock_not_channel_head_pending(world):
    _packages(world, {"herdr-core": "9"})
    world.hub.channel_rev = "f" * 40
    r = await check(world, TagKey(Condition.VERSION, "herdr-core>=1"))
    assert r.verdict == Verdict.PENDING and r.reason == "lock_not_channel_head"


@pytest.mark.parametrize(
    ("builds", "verdict"),
    [
        ([{"buildstatus": 0}], Verdict.MET),
        ([{"buildstatus": 4}], Verdict.PENDING),
        ([], Verdict.PENDING),
    ],
)
async def test_C13_green(world, builds, verdict):
    world.hub.hydra[("nixos", "unstable", "tested")] = builds
    assert (
        await check(
            world, TagKey(Condition.GREEN, "hydra.nixos.org/job/nixos/unstable/tested")
        )
    ).verdict == verdict


@pytest.mark.parametrize(
    ("state", "verdict"), [("merged", Verdict.MET), ("opened", Verdict.PENDING)]
)
async def test_C14_gitlab_list_endpoint(world, state, verdict):
    world.hub.gitlab[("GNOME/libgnome-volume-control", 38)] = {
        "iid": 38,
        "state": state,
    }
    key = TagKey(
        Condition.MERGED,
        "gitlab.gnome.org/GNOME/libgnome-volume-control/-/merge_requests/38",
    )
    assert (await check(world, key)).verdict == verdict
    [req] = world.hub.requests("GET", r"/merge_requests")
    assert req.path.endswith("/merge_requests") and "iids" in req.query


async def test_C15_discussion_closed_met(world):
    world.hub.discussions[("hyprwm/hyprland", 16756)] = {
        "closed": True,
        "stateReason": "RESOLVED",
    }
    r = await check(
        world, TagKey(Condition.CLOSED, "github.com/hyprwm/hyprland/discussions/16756")
    )
    assert r.verdict == Verdict.MET


@pytest.mark.parametrize("reason", ["DUPLICATE", "OUTDATED"])
async def test_C15_discussion_closed_duplicate_or_outdated_needs_human(world, reason):
    world.hub.discussions[("hyprwm/hyprland", 2)] = {
        "closed": True,
        "stateReason": reason,
    }
    r = await check(
        world, TagKey(Condition.CLOSED, "github.com/hyprwm/hyprland/discussions/2")
    )
    assert r.verdict == Verdict.NEEDS_HUMAN and r.reason == reason.lower()


@pytest.mark.parametrize("mode", ["forbidden", "http403"])
async def test_C15_discussion_without_auth_needs_human(world, mode):
    world.hub.discussions[("hyprwm/hyprland", 1)] = None
    if mode == "http403":
        world.hub.graphql_status = 403
    r = await check(
        world, TagKey(Condition.CLOSED, "github.com/hyprwm/hyprland/discussions/1")
    )
    assert r.verdict == Verdict.NEEDS_HUMAN and r.reason == "discussion_unreadable"


async def test_C08_anonymous_fallback_when_token_refused(world):
    world.hub.issues[("x/y", 3)] = {"number": 3, "state": "open"}
    world.hub.fail("GET", r"/repos/x/y/issues/3", 403)
    assert (
        await check(world, TagKey(Condition.CLOSED, "github.com/x/y/3"))
    ).verdict == Verdict.PENDING
    anon = world.hub.requests("GET", r"/repos/x/y/issues/3")[-1]
    assert "Authorization" not in anon.headers


async def test_C21_evidence_cache_reused_within_refresh_window(world):
    await check(world, KEY)
    await check(world, KEY)
    assert len(world.hub.requests("GET", r"/repos/up/stream/pulls/1")) == 1
