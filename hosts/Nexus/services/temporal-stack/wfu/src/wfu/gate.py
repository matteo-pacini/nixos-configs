"""The push gate (design §5.2): what a bot commit may change, judged
cumulatively from ``base_sha``. The trust boundary for Claude's output."""

from collections import Counter
from dataclasses import dataclass, field

from temporalio.exceptions import ApplicationError

from wfu import errors, policy, repo, tags
from wfu.errors import PolicyDetails
from wfu.models import TagKey

MAX_FILES = 10
MAX_CHANGED_LINES = 500
MAX_NEW_LINES = 20
MAX_NEW_LINE_BYTES = 200
MAX_NEW_BYTES = 4096
"""Bytes of one genuinely new line, and of all of them: line counts alone
do not bound new content."""
SYMLINK, GITLINK, EXEC = "120000", "160000", "100755"
_STATUS_RULES = {
    "A": "added_file",
    "R": "renamed_file",
    "C": "copied_file",
    "T": "type_changed",
}

TRIPWIRE = (
    "__noChroot",
    "__impure",
    "sandbox = false",
    "allowSubstitutes",
    "builtins.exec",
    "allow-unsafe-native-code",
    "extra-sandbox-paths",
    "/run/credentials",
    "CREDENTIALS_DIRECTORY",
    "x-access-token",
    "-----BEGIN",
    "AGE-SECRET-KEY-",
    "ghp_",
    "ghs_",
    "github_pat_",
    "sk-ant-",
)
"""Tokens no bot change or bot text should contain. A tripwire, not a
control: the gate's other rules and review are the controls."""


def tripwire(text: str) -> list[str]:
    """The TRIPWIRE tokens in ``text``."""
    return [t for t in TRIPWIRE if t in text]


@dataclass
class FileChange:
    """One entry of ``git diff-tree -M base head``; ``old``/``new`` are the
    blob's lines (empty for a missing side or a binary)."""

    status: str
    path: str
    old_path: str
    old_mode: str
    new_mode: str
    added: int = 0
    deleted: int = 0
    binary: bool = False
    old: list[str] = field(default_factory=list)
    new: list[str] = field(default_factory=list)


def _utf8(path: str) -> bool:
    try:
        path.encode()
        return True
    except UnicodeEncodeError:
        return False


def _norm(line: str) -> str:
    return " ".join(line.split())


def _other_tags(lines: list[str], key: TagKey) -> Counter[str]:
    return Counter(
        tags.tag_text(line)
        for line in lines
        if tags.is_tag_line(line) and tags.parse(line) != key
    )


def evaluate(
    key: TagKey, changes: list[FileChange], key_left: bool
) -> list[tuple[str, str]]:
    """Violated ``(rule, path)`` pairs of a cumulative change; empty when the
    change may be pushed. ``key_left``: the key still has a site at head."""
    out: list[tuple[str, str]] = []
    new_total = 0
    gone_total = 0
    new_bytes = 0
    for c in changes:
        if c.status not in ("M", "D"):
            out.append((_STATUS_RULES.get(c.status, "status"), c.path))
        for mode in (c.old_mode, c.new_mode):
            if mode == SYMLINK:
                out.append(("symlink", c.path))
            if mode == GITLINK:
                out.append(("gitlink", c.path))
        if EXEC in (c.old_mode, c.new_mode):
            out.append(("exec_bit", c.path))
        elif c.status == "M" and c.old_mode != c.new_mode:
            out.append(("mode_changed", c.path))
        if c.binary:
            out.append(("binary", c.path))
        if not all(map(_utf8, (c.path, c.old_path))):
            out.append(("non_utf8_path", c.path))
        if any(ch in p for p in (c.path, c.old_path) for ch in "\t\n"):
            out.append(("control_char_path", c.path))
        if policy.is_denied(c.path) or policy.is_denied(c.old_path):
            out.append(("denied_path", c.path))
        # Whitespace is insignificant only in Nix; elsewhere (shell, Lua,
        # YAML) a reindented line is a changed line.
        norm = _norm if c.path.endswith(".nix") else str
        old, new = Counter(map(norm, c.old)), Counter(map(norm, c.new))
        genuinely_new = new - old
        new_total += genuinely_new.total()
        new_bytes += sum(len(line.encode()) * n for line, n in genuinely_new.items())
        if any(len(line.encode()) > MAX_NEW_LINE_BYTES for line in genuinely_new):
            out.append(("new_line_too_long", c.path))
        # Symmetric with genuinely_new: a reordered or reindented line is
        # neither new nor deleted, so it cannot pay for new lines.
        gone_total += (old - new).total()
        if any(tripwire(line) for line in genuinely_new):
            out.append(("tripwire", c.path))
        if _other_tags(c.old, key) != _other_tags(c.new, key):
            out.append(("other_tags_changed", c.path))
    if len(changes) > MAX_FILES:
        out.append(("too_many_files", ""))
    if sum(c.added + c.deleted for c in changes) > MAX_CHANGED_LINES:
        out.append(("too_many_lines", ""))
    if new_total > MAX_NEW_LINES:
        out.append(("too_many_new_lines", ""))
    if new_bytes > MAX_NEW_BYTES:
        out.append(("too_many_new_bytes", ""))
    if new_total > gone_total:
        out.append(("not_removal_dominant", ""))
    if key_left:
        out.append(("key_not_removed", ""))
    if not changes:
        out.append(("empty", ""))
    return out


async def changes(base: str, head: str) -> list[FileChange]:
    """The cumulative change ``base..head`` from the clone."""
    raw = (
        await repo.git("diff-tree", "-r", "-z", "-M", "--no-commit-id", base, head)
    ).split(b"\0")
    stats = (
        await repo.git(
            "diff-tree", "-r", "-z", "-M", "--numstat", "--no-commit-id", base, head
        )
    ).split(b"\0")
    out: list[FileChange] = []
    i = 0
    while i < len(raw) - 1:
        old_mode, new_mode, old_sha, new_sha, status = raw[i].decode()[1:].split(" ")
        status = status[0]
        if status in "RC":
            old_path, new_path = (
                raw[i + 1].decode(errors="surrogateescape"),
                raw[i + 2].decode(errors="surrogateescape"),
            )
            i += 3
        else:
            old_path = new_path = raw[i + 1].decode(errors="surrogateescape")
            i += 2
        c = FileChange(status, new_path, old_path, old_mode, new_mode)
        for sha, mode, side in ((old_sha, old_mode, "old"), (new_sha, new_mode, "new")):
            if set(sha) != {"0"} and mode not in (GITLINK,):
                blob = await repo.git("cat-file", "blob", sha)
                setattr(c, side, blob.decode(errors="replace").splitlines())
        out.append(c)
    by_path = {c.path: c for c in out}
    j = 0
    while j < len(stats) - 1:
        added, deleted, name = stats[j].decode(errors="surrogateescape").split("\t", 2)
        if name:
            j += 1
        else:
            name = stats[j + 2].decode(errors="surrogateescape")
            j += 3
        c = by_path[name]
        if added == "-":
            c.binary, c.old, c.new = True, [], []
        else:
            c.added, c.deleted = int(added), int(deleted)
    return out


async def check(key: TagKey, base: str, head: str) -> list[FileChange]:
    """Raise PolicyViolation (``PolicyDetails``) unless ``base..head`` passes
    every rule; returns the change."""
    found = await changes(base, head)
    violations = evaluate(key, found, bool(await repo.sites(key, head)))
    if violations:
        raise ApplicationError(
            "gate: " + ", ".join(sorted({r for r, _ in violations})),
            PolicyDetails(
                sorted({r for r, _ in violations}),
                sorted({p for _, p in violations if p}),
            ),
            type=errors.POLICY_VIOLATION,
            non_retryable=True,
        )
    return found
