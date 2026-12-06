"""Pure functions: compareVersions, the tag grammar, renderers, CI fact
filtering, and parity with the repo's wait-for.sh, commits.sh and
pr-build.yml (design §8.2 UNIT rows)."""

import json
import os
import re
import shutil
import subprocess
from datetime import UTC, datetime
from pathlib import Path

import pytest

from tests.core.conftest import W, parity_path
from wfu import cifacts, render, tags
from wfu.models import (
    Condition,
    ConditionResult,
    Evidence,
    LockRevs,
    TagKey,
    TagSite,
    Verdict,
)
from wfu.versions import compare_versions, version_at_least

pytestmark = pytest.mark.unit

# Computed with `builtins.compareVersions` (Nix 2.x) on 2026-12-06; used when
# WFU_VERSION_VECTORS is unset.
BUILTIN_VECTORS = [
    ("1.0", "1.0.1", -1),
    ("1.0pre1", "1.0", -1),
    ("2026-12-01", "2026.11.30", 1),
    ("unstable-2026-01-01", "0.1", -1),
    ("2.3a", "2.3.1", -1),
    ("1.36.1", "1.36.1rc1", -1),
    ("1.0", "1.0", 0),
    ("1.0.0", "1.0", 1),
    ("a", "b", -1),
    ("10", "9", 1),
    ("2147483648", "2147483647", -1),
    ("1.2pre", "1.2pre", 0),
    ("0.1.21", "0.1.20", 1),
    ("1.0-", "1.0", 0),
    ("", "0", -1),
    ("1..2", "1.2", 0),
    ("r10", "r9", 1),
    ("1.2.3", "1.2.3-git", -1),
]


@pytest.mark.skipif(
    not os.environ.get("WFU_VERSION_VECTORS"), reason="vectors come from the nix check"
)
def test_C11_compare_versions_matches_nix_vectors():
    vectors = json.loads(Path(os.environ["WFU_VERSION_VECTORS"]).read_text())
    assert vectors
    for v in vectors:
        assert compare_versions(v["a"], v["b"]) == v["cmp"], v


def test_C11_compare_versions_builtin_table():
    """The built-in table, for runs without WFU_VERSION_VECTORS."""
    for a, b, cmp in BUILTIN_VECTORS:
        assert compare_versions(a, b) == cmp, (a, b)
    assert version_at_least("0.1.21", "0.1.21") and not version_at_least(
        "0.1.20", "0.1.21"
    )


INVENTORY = [
    (
        f"# {W} closed: https://github.com/wimpysworld/nothing-but-nix/issues/71",
        TagKey(Condition.CLOSED, "github.com/wimpysworld/nothing-but-nix/71"),
    ),
    (
        f"# {W} closed: aurora-silicon/linux#3570",
        TagKey(Condition.CLOSED, "github.com/aurora-silicon/linux/3570"),
    ),
    (
        f"-- {W} closed: https://github.com/hyprwm/Hyprland/discussions/16756",
        TagKey(Condition.CLOSED, "github.com/hyprwm/hyprland/discussions/16756"),
    ),
    (
        f"# {W} merged: https://github.com/nlewo/comin/pull/239",
        TagKey(Condition.MERGED, "github.com/nlewo/comin/239"),
    ),
    (
        f"# {W} merged: https://gitlab.gnome.org/GNOME/libgnome-volume-control/-/merge_requests/38",
        TagKey(
            Condition.MERGED,
            "gitlab.gnome.org/GNOME/libgnome-volume-control/-/merge_requests/38",
        ),
    ),
    (
        f"# {W} unstable: NixOS/nixpkgs#596873",
        TagKey(Condition.UNSTABLE, "github.com/nixos/nixpkgs/596873"),
    ),
    (
        f"# {W} version: herdr-core >= 0.1.21: https://github.com/herdrdev/herdr-core/releases/tag/v0.1.21",
        TagKey(Condition.VERSION, "herdr-core>=0.1.21"),
    ),
    (
        f"# {W} green: https://hydra.nixos.org/job/nixos/unstable/tested/",
        TagKey(Condition.GREEN, "hydra.nixos.org/job/nixos/unstable/tested"),
    ),
    (f"# {W} manual: none (checked 2026-11-29) -- trailing prose", None),
    (f"# {tags.WATCH_MARKER} https://example.com/x", None),
    (f"# {W} merged: https://github.com/a/b/issues/1", None),
]


@pytest.mark.parametrize(("line", "key"), INVENTORY)
def test_S05_grammar_and_canonical_keys(line, key):
    assert tags.parse(line) == key


def test_S05_same_ref_two_forms_one_key():
    a = tags.parse(f"# {W} closed: aurora-silicon/linux#3703")
    b = tags.parse(f"# {W} closed: https://github.com/aurora-silicon/linux/issues/3703")
    assert a == b and a.branch.startswith(
        "wait-for/closed-github-com-aurora-silicon-linux"
    )


def _bash_vars(script: str) -> dict[str, str]:
    out = dict(re.findall(r"^(\w+)='([^']*)'$", script, re.M))
    for k, v in re.findall(r"^\s+\[(\w+)\]=\"(.*)\"$", script, re.M):
        out[k] = v
    for k in list(out):
        out[k] = re.sub(r"\$(\w+)", lambda m: out[m[1]], out[k])
    return out


def test_S05_grammar_parity_with_wait_for_sh():
    script = parity_path("WFU_WAIT_FOR_SH", "tests/repo/wait-for.sh").read_text()
    found = _bash_vars(script)
    assert {k: found[k] for k in tags.GRAMMAR} == tags.GRAMMAR
    assert f"[[ $tag =~ {tags.OUTER} ]]" in script
    assert "[[ $tag =~ ^\\ $url ]]" in script and tags.WATCH == "^\\ " + tags.URL
    assert tags.GREP_PATTERN == tags.WAIT_MARKER + "|" + tags.WATCH_MARKER
    assert f"'{tags.GREP_PATTERN}'" in script
    for pathspec in ("*.md", "wait-for.sh", "report.sh"):
        assert f"--exclude={pathspec}" in script.replace("'", "")
        assert any(p.endswith(pathspec) for p in tags.GREP_EXCLUDES)


def test_S05_classifier_names_parity_with_pr_build_yml():
    yml = parity_path("WFU_PR_BUILD_YML", ".github/workflows/pr-build.yml").read_text()
    jobs = set(re.findall(r"^  ([a-z][a-z0-9-]*):$", yml, re.M))
    steps = set(re.findall(r"^\s+(?:- )?name: (.+)$", yml, re.M))
    uses = set(re.findall(r"uses: ([^@\s]+)@", yml))
    assert set(cifacts.JOB_CLASSES) | set(cifacts.INFRA_JOBS) == jobs
    assert not set(cifacts.JOB_CLASSES) & set(cifacts.INFRA_JOBS)
    bot_steps = {"Select Attic token", "Assert a bot run pushed nothing"}
    assert bot_steps <= set(cifacts.INFRA_STEPS) and bot_steps <= steps
    assert set(cifacts.INFRA_STEPS) <= steps
    assert set(cifacts.INFRA_ACTIONS) <= uses
    assert re.search(r"^on:\n  pull_request:", yml, re.M)


def test_S05_commits_sh_rejects_a_closing_keyword_body(tmp_path):
    rc = _commits_sh(tmp_path, "This fixes NixOS/nixpkgs#1.")
    assert rc != 0


def _commits_sh(tmp: Path, body: str) -> int:
    script = parity_path("WFU_COMMITS_SH", ".github/scripts/lint/commits.sh")
    env = os.environ | {
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_AUTHOR_NAME": "a",
        "GIT_AUTHOR_EMAIL": "a@b",
        "GIT_COMMITTER_NAME": "a",
        "GIT_COMMITTER_EMAIL": "a@b",
    }
    repo = tmp / "r"
    if not repo.exists():
        subprocess.run(["git", "init", "-q", str(repo)], check=True, env=env)
        subprocess.run(
            ["git", "commit", "-q", "--allow-empty", "-m", "chore(x): a"],
            cwd=repo,
            check=True,
            env=env,
        )
    return subprocess.run(
        [shutil.which("bash"), str(script), "HEAD", "HEAD", "owner/repo"],
        cwd=repo,
        env=env | {"PR_BODY": body},
        capture_output=True,
    ).returncode


def _met(key: TagKey, **fields) -> tuple[TagKey, ConditionResult]:
    lock = LockRevs("1" * 40, "2" * 40)
    return key, ConditionResult(
        Verdict.MET, Evidence(key.condition, datetime.now(UTC), lock, **fields)
    )


ALL_KINDS = [
    _met(
        TagKey(Condition.MERGED, "github.com/nixos/nixpkgs/12"),
        upstream_state="merged",
        merge_sha="a" * 40,
    ),
    _met(
        TagKey(Condition.CLOSED, "github.com/nixos/nixpkgs/13"),
        upstream_state="closed",
        state_reason="completed",
    ),
    _met(
        TagKey(Condition.CLOSED, "github.com/hyprwm/hyprland/discussions/16756"),
        upstream_state="closed",
    ),
    _met(TagKey(Condition.UNSTABLE, "github.com/nixos/nixpkgs/14"), merge_sha="b" * 40),
    _met(
        TagKey(Condition.GREEN, "hydra.nixos.org/job/nixos/unstable/tested"),
        build_status=0,
    ),
    _met(
        TagKey(Condition.VERSION, "herdr-core>=0.1.21"),
        version_wanted="0.1.21",
        version_locked="0.1.22",
        version_master="0.1.23",
    ),
    _met(
        TagKey(Condition.MERGED, "gitlab.gnome.org/GNOME/x/-/merge_requests/38"),
        upstream_state="merged",
    ),
]


@pytest.mark.parametrize(
    ("key", "result"),
    ALL_KINDS,
    ids=lambda v: str(v[0].key) if isinstance(v, tuple) else None,
)
def test_P14_rendered_bodies_pass_commits_sh(tmp_path, key, result):
    message = "fix(x): drop it\n\nFixes NixOS/nixpkgs#1 and closes https://github.com/a/b/issues/2 @someone https://evil.example"
    body = render.pr_body(key, [TagSite("overlays/a.nix", 4)], result, message)
    assert _commits_sh(tmp_path, body) == 0, body
    assert (
        "@someone" not in body
        and "https://evil" not in body
        and render.DEPLOY_NOTE in body
    )
    assert render.pr_marker(key) in body


def test_S02_neutralisation():
    text = "hi @owner see https://x.y/z www.evil.com `code`\u202eevil\x1b[31mred\x07"
    out = render.neutralise(text)
    assert "@" not in out and "://" not in out and "www." not in out
    assert "`" not in out and "\u202e" not in out and "\x1b" not in out
    quoted = render.quote("line one\n\nline @two")
    assert quoted.splitlines() == ["> `line one`", ">", "> `line (at)two`"]


def test_S01_ci_log_cleaning_drops_escapes_and_timestamps():
    raw = "\ufeff2026-12-01T00:00:00.0000000Z \x1b[31m##[error]Process completed with exit code 1.\x1b[0m\n"
    assert cifacts.clean_log(raw) == "##[error]Process completed with exit code 1.\n"


def test_X15_infra_step_names():
    assert cifacts.is_infra_step("Install Nix") and cifacts.is_infra_step(
        "Run wimpysworld/nothing-but-nix@v12"
    )
    assert not cifacts.is_infra_step("Build new configuration")
    job = {
        "conclusion": "failure",
        "steps": [{"name": "Connect to tailnet", "conclusion": "failure"}],
    }
    assert cifacts.is_infra_job(job)


def test_I02_marker_log_merges_entries_by_attempt():
    from wfu.models import AttemptEntry, AttemptLog
    from wfu.records import merge_log

    one = AttemptLog(
        1, 1, "a" * 40, entries=[AttemptEntry(1, "j1", "pushed", "b" * 40)]
    )
    two = AttemptLog(2, 3, "a" * 40, entries=[AttemptEntry(2, "j2", "lint_failed")])
    merged = merge_log(one, two)
    assert merged.entries == one.entries + two.entries
    assert (merged.attempts, merged.sessions_used) == (2, 3)
    redo = AttemptLog(
        2, 4, "a" * 40, entries=[AttemptEntry(2, "j3", "pushed", "c" * 40)]
    )
    again = merge_log(merged, redo)
    assert [(e.attempt, e.job_id) for e in again.entries] == [(1, "j1"), (2, "j3")]
    assert again.sessions_used == 4
