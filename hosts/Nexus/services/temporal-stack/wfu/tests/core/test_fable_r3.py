"""Fable round 3: the gate is cumulative from base_sha, upstream refs in
commit messages, and whitespace that matters outside Nix."""

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import A_NIX_REMOVED, KEY, lock_json
from tests.core.test_gate import removal, rules
from wfu import activities, errors, push
from wfu.gate import FileChange

pytestmark = pytest.mark.act


def _big(lines: list[str]) -> str:
    return "{\n" + "".join(f"  {line}\n" for line in lines) + "}\n"


async def _fails(world, req) -> ApplicationError:
    with pytest.raises(ApplicationError) as info:
        await world.run(activities.push_branch, req)
    return info.value


async def test_P20_attempt2_legal_alone_illegal_in_sum(world):
    old = [f"d{i} = {i};" for i in range(30)]
    world.base = world.remote.commit(
        "master", {"overlays/big.nix": _big(old)}, "chore(x): big"
    )
    one_lines = old[16:] + [f"n{i} = {i};" for i in range(15)]  # 16 deleted, 15 new
    diff1 = world.remote.diff(
        world.base,
        {"overlays/a.nix": A_NIX_REMOVED, "overlays/big.nix": _big(one_lines)},
    )
    one = await world.run(activities.push_branch, world.req(diff=diff1))
    two_lines = one_lines[10:] + [
        f"m{i} = {i};" for i in range(10)
    ]  # 10 deleted, 10 new
    diff2 = world.remote.diff(one.head, {"overlays/big.nix": _big(two_lines)})
    req = world.req(
        attempt=2, job_id="j2", start_sha=one.head, diff=diff2, expected_remote=one.head
    )
    err = await _fails(world, req)
    assert err.type == errors.POLICY_VIOLATION
    assert "too_many_new_lines" in err.details[0].rules
    assert world.remote.head(KEY.branch) == one.head


async def test_P09_denied_path_from_an_earlier_attempt_still_counts(world):
    # Attempt 1 as it stands on the remote: bot-made, but touching flake.lock.
    head = world.remote.commit(
        KEY.branch,
        {"overlays/a.nix": A_NIX_REMOVED, "flake.lock": lock_json(nixpkgs="9" * 40)},
        "fix(x): attempt one",
        who=world.bot(),
        base=world.base,
    )
    diff = world.remote.diff(
        head, {"overlays/a.nix": "{ pkgs, ... }:\n{\n  bar = 2;\n}\n"}
    )
    req = world.req(
        attempt=2, job_id="j2", start_sha=head, diff=diff, expected_remote=head
    )
    err = await _fails(world, req)
    assert err.type == errors.POLICY_VIOLATION
    assert "denied_path" in err.details[0].rules


@pytest.mark.parametrize(
    "ref",
    ["up/stream#1", "https://github.com/up/stream/pull/1", "github.com/a/b/issues/2"],
)
async def test_A13_upstream_ref_outside_backticks_rejected(world, ref):
    err = await _fails(
        world, world.req(message=f"fix(x): drop\n\nUpstream {ref} landed.\n")
    )
    assert err.type == errors.LOCAL_LINT_FAILED
    assert [f.message for f in err.details[0].facts.lint] == [push.MESSAGE_UPSTREAM_REF]
    assert push.MESSAGE_UPSTREAM_REF in push.LINT_MESSAGES
    assert world.remote.head(KEY.branch) is None


async def test_A13_upstream_ref_in_backticks_accepted(world):
    msg = "fix(x): drop\n\nUpstream `up/stream#1` landed.\n"
    assert (await world.run(activities.push_branch, world.req(message=msg))).head


def _reindent(path: str) -> FileChange:
    old = [f"  echo {i}" for i in range(21)]
    new = [f"    echo {i}" for i in range(21)]
    return FileChange("M", path, path, "100644", "100644", 21, 21, old=old, new=new)


@pytest.mark.unit
def test_P09_reindented_shell_lines_are_new_lines():
    assert "too_many_new_lines" in rules([removal(), _reindent("scripts/x.sh")])


@pytest.mark.unit
def test_P09_reindented_nix_lines_are_not_new_lines():
    assert "too_many_new_lines" not in rules([removal(), _reindent("overlays/x.nix")])
