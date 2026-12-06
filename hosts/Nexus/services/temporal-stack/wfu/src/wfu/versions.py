"""Nix's ``builtins.compareVersions``, ported from nix ``src/libstore/names.cc``."""

_INT_MAX = 2**31 - 1


def _components(v: str) -> list[str]:
    out = []
    i, n = 0, len(v)
    while i < n:
        while i < n and v[i] in ".-":
            i += 1
        if i == n:
            break
        j = i
        if v[i].isascii() and v[i].isdigit():
            while j < n and v[j].isascii() and v[j].isdigit():
                j += 1
        else:
            while (
                j < n and not (v[j].isascii() and v[j].isdigit()) and v[j] not in ".-"
            ):
                j += 1
        out.append(v[i:j])
        i = j
    return out


def _int(c: str) -> int | None:
    # string2Int<int>: a component past INT_MAX is not a number.
    if c and c.isascii() and c.isdigit() and int(c) <= _INT_MAX:
        return int(c)
    return None


def _lt(c1: str, c2: str) -> bool:
    n1, n2 = _int(c1), _int(c2)
    if n1 is not None and n2 is not None:
        return n1 < n2
    if c1 == "" and n2 is not None:
        return True
    if c1 == "pre" and c2 != "pre":
        return True
    if c2 == "pre":
        return False
    if n2 is not None:
        return True
    if n1 is not None:
        return False
    return c1.encode() < c2.encode()


def compare_versions(v1: str, v2: str) -> int:
    """-1, 0 or 1 exactly as ``builtins.compareVersions v1 v2``."""
    a, b = _components(v1), _components(v2)
    for i in range(max(len(a), len(b))):
        c1 = a[i] if i < len(a) else ""
        c2 = b[i] if i < len(b) else ""
        if _lt(c1, c2):
            return -1
        if _lt(c2, c1):
            return 1
    return 0


def version_at_least(v: str, wanted: str) -> bool:
    """``lib.versionAtLeast v wanted``."""
    return compare_versions(wanted, v) != 1
