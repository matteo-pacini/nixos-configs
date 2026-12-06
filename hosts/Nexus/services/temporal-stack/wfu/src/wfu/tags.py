"""Tag grammar, canonical keys and master scans (design §2.1).

The grammar mirrors ``tests/repo/wait-for.sh``; a parity test compares the
regexes below with that file. The marker strings are built by
concatenation because wait-for.sh greps every non-Markdown file for them.
"""

import re
from collections import defaultdict
from collections.abc import Iterable
from dataclasses import dataclass

from wfu.models import Condition, ScannedTag, TagKey, TagSite

WAIT_MARKER = "WAIT" + "-FOR"
WATCH_MARKER = "WAT" + "CH:"
GREP_PATTERN = f"{WAIT_MARKER}|{WATCH_MARKER}"
"""ERE for ``git grep -E``: every line that holds a tag or looks like one."""
GREP_EXCLUDES = (":!*.md", ":!**/wait-for.sh", ":!**/report.sh")
"""Pathspecs wait-for.sh also skips."""

# POSIX ERE, character for character as wait-for.sh expands them.
GHNUM = r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+"
URL = r"https?://[^ ]+"
GH = r"https://github\.com/[^/ ]+/[^/ ]+"
GRAMMAR = {
    "unstable": f"^({GHNUM}|{URL})",
    "merged": f"^({GHNUM}|{GH}/pull/[0-9]+|https://gitlab\\.[^/ ]+/[^ ]+/-/merge_requests/[0-9]+)",
    "closed": f"^({GHNUM}|{GH}/(issues|pull|discussions)/[0-9]+)",
    "green": f"^{URL}",
    "version": f"^[A-Za-z0-9_.+-]+ >= [0-9][^ :]*: {URL}",
    "manual": r"^(" + URL + r"|none) \(checked [0-9]{4}-[0-9]{2}-[0-9]{2}\)",
}
OUTER = r"^\ (unstable|merged|closed|green|version|manual):\ (.*)$"
WATCH = f"^\\ {URL}"

_GRAMMAR = {k: re.compile(v) for k, v in GRAMMAR.items()}
_OUTER = re.compile(OUTER)
_WATCH = re.compile(WATCH)
_GH_NUM = re.compile(r"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([0-9]+)")
_GH_URL = re.compile(
    r"^https://github\.com/([^/ ]+)/([^/ ]+)/(issues|pull|discussions|commit)/([0-9A-Za-z]+)"
)
_VERSION = re.compile(r"^([A-Za-z0-9_.+-]+) >= ([0-9][^ :]*): ")


def is_tag_line(text: str) -> bool:
    return WAIT_MARKER in text or WATCH_MARKER in text


def well_formed(text: str) -> bool:
    """Whether a line holding a marker passes wait-for.sh's grammar check."""
    if WAIT_MARKER in text:
        m = _OUTER.match(text.split(WAIT_MARKER, 1)[1])
        return bool(m and _GRAMMAR[m[1]].match(m[2]))
    return bool(_WATCH.match(text.split(WATCH_MARKER, 1)[1]))


def canonical_ref(condition: Condition, rest: str) -> str:
    """The canonical ref of a well-formed tag's text after ``<condition>: ``.

    GitHub issues and PRs (``o/r#N`` or URL) become ``github.com/o/r/N`` with
    owner and repo lower-cased (one number space per repo); discussions and
    commits keep their kind; other URLs lose scheme, fragment, query and
    trailing ``/``, with the host lower-cased; ``version`` becomes
    ``<attr>>=<version>``.
    """
    if condition == Condition.VERSION:
        m = _VERSION.match(rest)
        assert m
        return f"{m[1]}>={m[2]}"
    token = rest.split(" ", 1)[0]
    if m := _GH_NUM.match(token):
        return f"github.com/{m[1].lower()}/{m[2].lower()}/{m[3]}"
    if m := _GH_URL.match(token):
        owner, repo, kind, ident = m[1].lower(), m[2].lower(), m[3], m[4]
        if kind in ("issues", "pull"):
            return f"github.com/{owner}/{repo}/{ident}"
        return f"github.com/{owner}/{repo}/{kind}/{ident.lower()}"
    url = re.sub(r"^https?://", "", token).split("#", 1)[0].split("?", 1)[0].rstrip("/")
    host, _, path = url.partition("/")
    return f"{host.lower()}/{path}" if path else host.lower()


def parse(text: str) -> TagKey | None:
    """The key of a line's well-formed WAIT tag with a workflow condition;
    None for manual, WATCH, malformed or untagged lines."""
    if WAIT_MARKER not in text or not well_formed(text):
        return None
    m = _OUTER.match(text.split(WAIT_MARKER, 1)[1])
    assert m
    if m[1] == "manual":
        return None
    condition = Condition(m[1])
    return TagKey(condition, canonical_ref(condition, m[2]))


def tag_text(text: str) -> str:
    """A tag line from its marker on, trailing space stripped: what the
    gate's per-file tag multiset compares."""
    i = min(i for i in (text.find(WAIT_MARKER), text.find(WATCH_MARKER)) if i >= 0)
    return text[i:].rstrip()


@dataclass(frozen=True)
class GrepHit:
    path: str
    line: int
    text: str


def parse_grep(output: str, rev: str) -> list[GrepHit]:
    """Hits of ``git grep -nIE GREP_PATTERN <rev> -- GREP_EXCLUDES``."""
    hits = []
    prefix = f"{rev}:"
    for raw in output.splitlines():
        rest = raw.removeprefix(prefix)
        path, line, text = rest.split(":", 2)
        hits.append(GrepHit(path, int(line), text))
    return hits


def scan(hits: Iterable[GrepHit]) -> list[ScannedTag]:
    """Keys with their sites, sorted by key; tags in patch files are
    skipped (the lint rejects them)."""
    sites: dict[TagKey, list[TagSite]] = defaultdict(list)
    for hit in hits:
        if hit.path.endswith((".patch", ".diff")):
            continue
        if key := parse(hit.text):
            sites[key].append(TagSite(hit.path, hit.line))
    return [
        ScannedTag(k, sorted(v, key=lambda s: (s.path, s.line)))
        for k, v in sorted(sites.items(), key=lambda kv: kv[0].key)
    ]


MALFORMED = "malformed tag"
IN_PATCH = "tag in a patch file"
LINT_MESSAGES = (MALFORMED, IN_PATCH)
"""Every message ``lint`` produces."""


def lint(path: str, lines: Iterable[tuple[int, str]]) -> list[str]:
    """wait-for.sh's findings for one file's lines, as ``path:line: problem``."""
    out = []
    patch = path.endswith((".patch", ".diff"))
    for n, text in lines:
        if not is_tag_line(text):
            continue
        if patch:
            out.append(f"{path}:{n}: {IN_PATCH}")
        elif not well_formed(text):
            out.append(f"{path}:{n}: {MALFORMED}")
    return out
