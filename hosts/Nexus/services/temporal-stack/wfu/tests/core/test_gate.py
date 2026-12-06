"""The push gate (design §5.2): one test per rule, pure and through
push_branch."""

import pytest
from temporalio.exceptions import ApplicationError

from tests.core.conftest import A_NIX, A_NIX_REMOVED, B_NIX, KEY, W
from wfu import activities, errors, gate, tags
from wfu.errors import PolicyDetails
from wfu.gate import FileChange

A_OLD = A_NIX.splitlines()
A_NEW = A_NIX_REMOVED.splitlines()


def removal(**kw) -> FileChange:
    args = dict(
        status="M",
        path="overlays/a.nix",
        old_path="overlays/a.nix",
        old_mode="100644",
        new_mode="100644",
        added=0,
        deleted=3,
        old=A_OLD,
        new=A_NEW,
    )
    return FileChange(**(args | kw))


def rules(changes, key_left=False) -> set[str]:
    return {r for r, _ in gate.evaluate(KEY, changes, key_left)}


@pytest.mark.unit
def test_P09_clean_removal_passes():
    assert rules([removal()]) == set()


@pytest.mark.unit
def test_P09_symlink_rejected():
    assert "symlink" in rules(
        [
            removal(),
            FileChange(
                "M",
                "cred",
                "cred",
                "120000",
                "120000",
                1,
                1,
                ["a.nix"],
                ["/run/credentials/x"],
            ),
        ]
    )


@pytest.mark.unit
def test_P09_gitlink_rejected():
    assert "gitlink" in rules(
        [removal(), FileChange("A", "sub", "sub", "000000", "160000")]
    )


@pytest.mark.unit
def test_P09_exec_bit_rejected():
    assert "exec_bit" in rules([removal(new_mode="100755")])


@pytest.mark.unit
@pytest.mark.parametrize(
    ("status", "rule"),
    [("A", "added_file"), ("R", "renamed_file"), ("T", "type_changed")],
)
def test_P09_status_added_renamed_type_changed_rejected(status, rule):
    assert rule in rules(
        [
            removal(),
            FileChange(
                status, "overlays/c.nix", "overlays/old.nix", "100644", "100644"
            ),
        ]
    )


@pytest.mark.unit
def test_P09_binary_rejected():
    assert "binary" in rules(
        [
            removal(),
            FileChange("M", "img.png", "img.png", "100644", "100644", binary=True),
        ]
    )


@pytest.mark.unit
@pytest.mark.parametrize(
    "path",
    [
        ".GitHub/workflows/x.yml",
        "SECRETS/a",
        "Flake.NIX",
        "flake.lock",
        "x/y/agents.md",
        "hosts/nexus/services/temporal-stack/a.nix",
        "k.AGE",
        "README.md",
        ".gitmodules",
        "Tests/x.nix",
        "lib/ssh-mesh.nix",
        ".claude/s.json",
        "CLAUDE.md",
    ],
)
def test_P09_denied_path_case_variants_rejected(path):
    assert "denied_path" in rules(
        [removal(), FileChange("M", path, path, "100644", "100644", 0, 1, ["x"], [])]
    )


@pytest.mark.unit
def test_P09_noChroot_tripwire_rejected():
    new = A_NEW[:2] + ["  __noChroot = true;"] + A_NEW[2:]
    assert "tripwire" in rules([removal(added=1, new=new)])


@pytest.mark.unit
def test_P09_moved_lines_count_as_new():
    moved = [f"  v{i} = {i};" for i in range(21)]
    b_old = B_NIX.splitlines()
    a = removal(added=21, deleted=3, new=A_NEW[:2] + moved + A_NEW[2:])
    b = FileChange(
        "M",
        "overlays/b.nix",
        "overlays/b.nix",
        "100644",
        "100644",
        0,
        21,
        b_old[:2] + moved + b_old[2:],
        b_old,
    )
    assert {"too_many_new_lines"} <= rules([a, b])


@pytest.mark.unit
def test_P09_moved_tag_rejected():
    tag = f"  # {W} closed: https://github.com/other/repo/issues/2"
    b_old = B_NIX.splitlines()
    b = FileChange(
        "M",
        "overlays/b.nix",
        "overlays/b.nix",
        "100644",
        "100644",
        0,
        1,
        b_old,
        [line for line in b_old if line != tag],
    )
    a = removal(added=1, new=A_NEW[:2] + [tag] + A_NEW[2:])
    assert "other_tags_changed" in rules([a, b])


@pytest.mark.unit
def test_P09_key_site_left_rejected():
    assert "key_not_removed" in rules([removal()], key_left=True)


@pytest.mark.unit
def test_P09_caps_files_lines_and_removal_dominance():
    many = [
        FileChange("M", f"f{i}.nix", f"f{i}.nix", "100644", "100644", 0, 1, ["x"], [])
        for i in range(11)
    ]
    assert "too_many_files" in rules(many)
    huge = removal(deleted=501, old=[f"l{i}" for i in range(501)], new=[])
    assert "too_many_lines" in rules([huge])
    grow = removal(
        added=5,
        deleted=3,
        new=A_NEW + ["  a = 1;", "  b = 2;", "  c = 3;", "  d = 4;", "  e = 5;"],
    )
    assert "not_removal_dominant" in rules([grow])


@pytest.mark.unit
def test_C18_one_of_several_sites_left_is_policy_violation():
    assert "key_not_removed" in rules([removal()], key_left=True)


@pytest.mark.unit
def test_S02_tripwire_tokens():
    assert gate.tripwire("x ghs_abc y") == ["ghs_"]
    assert gate.tripwire("nothing here") == []


# --- through push_branch -----------------------------------------------------


async def _violation(world, req) -> set[str]:
    with pytest.raises(ApplicationError) as info:
        await world.run(activities.push_branch, req)
    assert info.value.type == errors.POLICY_VIOLATION, info.value
    assert world.remote.head(KEY.branch) is None
    d = info.value.details[0]
    return set(
        (
            d
            if isinstance(d, PolicyDetails)
            else errors.details_of(info.value, PolicyDetails)
        ).rules
    )


def _commit_symlink(world, path: str, target: str) -> None:
    r = world.remote
    r.git("fetch", "-q", "origin")
    r.git("checkout", "-q", "-B", "master", "origin/master")
    blob = r.git("hash-object", "-w", "--stdin", input=target)
    r.git("update-index", "--add", "--cacheinfo", f"120000,{blob},{path}")
    r.git("commit", "-q", "-m", "chore(test): link")
    r.git("push", "-q", "origin", "HEAD:refs/heads/master")
    world.base = r.head("master")


@pytest.mark.act
async def test_P09_symlink_to_credential_via_push(world):
    _commit_symlink(world, "overlays/link", "a.nix")
    diff = world.remote.diff(
        world.base,
        {"overlays/a.nix": A_NIX_REMOVED},
        symlinks={
            "overlays/link": "/run/credentials/wfu-worker.service/github-app-key"
        },
    )
    assert "symlink" in await _violation(world, world.req(diff=diff))


@pytest.mark.act
async def test_P09_gitlink_via_push(world):
    sub = "c" * 40
    diff = world.remote.diff(world.base, {"overlays/a.nix": A_NIX_REMOVED}) + (
        f"diff --git a/vendor b/vendor\nnew file mode 160000\nindex 0000000..{sub}\n--- /dev/null\n+++ b/vendor\n@@ -0,0 +1 @@\n+Subproject commit {sub}\n"
    )
    assert {"gitlink", "added_file"} <= await _violation(world, world.req(diff=diff))


@pytest.mark.act
async def test_P09_exec_bit_via_push(world):
    diff = world.remote.diff(world.base, {"overlays/a.nix": A_NIX_REMOVED}).replace(
        "diff --git a/overlays/a.nix b/overlays/a.nix\n",
        "diff --git a/overlays/a.nix b/overlays/a.nix\nold mode 100644\nnew mode 100755\n",
    )
    assert "exec_bit" in await _violation(world, world.req(diff=diff))


@pytest.mark.act
async def test_P09_binary_via_push(world):
    diff = world.remote.diff(
        world.base, {"overlays/a.nix": A_NIX_REMOVED, "README.txt": "bin\0ary\n"}
    )
    assert "binary" in await _violation(world, world.req(diff=diff))


@pytest.mark.act
async def test_P09_denied_path_via_push(world):
    diff = world.remote.diff(
        world.base,
        {
            "overlays/a.nix": A_NIX_REMOVED,
            ".github/scripts/lint/commits.sh": "exit 0\n",
        },
    )
    assert "denied_path" in await _violation(world, world.req(diff=diff))


@pytest.mark.act
@pytest.mark.parametrize("path", [".GitHub/notes.txt", "Secrets/n.txt", "x/Agents.MD"])
async def test_P09_denied_path_case_variant_via_push(world, path):
    world.base = world.remote.commit("master", {path: "one\ntwo\n"}, "docs(test): add")
    diff = world.remote.diff(
        world.base, {"overlays/a.nix": A_NIX_REMOVED, path: "one\n"}
    )
    assert "denied_path" in await _violation(world, world.req(diff=diff))


@pytest.mark.unit
def test_P09_non_utf8_path_rejected():
    bad = b"overlays/\xff.nix".decode(errors="surrogateescape")
    assert "non_utf8_path" in rules(
        [removal(), FileChange("M", bad, bad, "100644", "100644", 0, 1, ["x"], [])]
    )


@pytest.mark.act
async def test_P09_cumulative_limit_across_attempts(world):
    first = A_NIX_REMOVED.replace(
        "  bar = 1;\n", "".join(f"  v{i} = {i};\n" for i in range(2)) + "  bar = 1;\n"
    )
    one = await world.run(
        activities.push_branch,
        world.req(diff=world.remote.diff(world.base, {"overlays/a.nix": first})),
    )
    b = B_NIX.replace(
        "  qux = 2;\n", "  qux = 2;\n" + "".join(f"  w{i} = {i};\n" for i in range(2))
    )
    diff = world.remote.diff(one.head, {"overlays/b.nix": b})
    with pytest.raises(ApplicationError) as info:
        await world.run(
            activities.push_branch,
            world.req(
                attempt=2,
                job_id="j2",
                start_sha=one.head,
                diff=diff,
                expected_remote=one.head,
            ),
        )
    d = info.value.details[0]
    assert "not_removal_dominant" in d.rules
    assert world.remote.head(KEY.branch) == one.head


@pytest.mark.unit
def test_P09_tag_text_multiset_uses_marker_onwards():
    assert (
        tags.tag_text(f"   # {W} manual: none (checked 2026-01-01)  ")
        == f"{W} manual: none (checked 2026-01-01)"
    )
