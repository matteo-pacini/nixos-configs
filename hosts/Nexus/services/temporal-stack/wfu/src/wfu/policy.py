"""Paths a bot patch may never touch: design §5.2, plus Caddy's config (its
source-IP gate is the Temporal UI's only access control) and Nexus'
secrets.nix (it wires the credentials). Pure; safe in the workflow
sandbox."""

import unicodedata
from fnmatch import fnmatchcase

DENIED = (
    ".github/**",
    "secrets/**",
    "*.age",
    "flake.nix",
    "flake.lock",
    "tests/**",
    "lib/ssh-mesh.nix",
    "AGENTS.md",
    "**/AGENTS.md",
    "CLAUDE.md",
    ".claude/**",
    ".gitattributes",
    ".gitmodules",
    "hosts/Nexus/services/temporal-stack/**",
    "README.md",
    "hosts/Nexus/services/caddy.nix",
    "hosts/Nexus/secrets.nix",
)


def _fold(s: str) -> str:
    return unicodedata.normalize("NFC", s).casefold()


def is_denied(path: str) -> bool:
    """Whether repo-relative ``path`` matches a DENIED pattern, compared
    NFC-normalised and case-folded.

    Gitignore semantics: a pattern without ``/`` (or ``**/name``) matches any
    path component at any depth; ``dir/**`` matches everything below ``dir``
    at the repo root; any other pattern matches the whole path.
    """
    folded = _fold(path)
    parts = folded.split("/")
    for pattern in map(_fold, DENIED):
        name = pattern.removeprefix("**/")
        if "/" not in name:
            if any(fnmatchcase(part, name) for part in parts):
                return True
        elif pattern.endswith("/**"):
            if folded.startswith(pattern[:-2]):
                return True
        elif fnmatchcase(folded, pattern):
            return True
    return False
