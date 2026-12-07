"""Every row of the design's test matrix (§8.2), and every hold-switch row (H),
has at least one test.

A test covers a row when one ``_``-separated part of its function name is the
row ID, with the ``-`` dropped from Z IDs (``test_Z01_…``).
"""

import ast
from pathlib import Path

import pytest

pytestmark = pytest.mark.unit


def _ids(prefix: str, last: int) -> list[str]:
    return [f"{prefix}{n:02d}" for n in range(1, last + 1)]


# The design's §8.2 rows; a range row (R01-R09, I01-I04, …) is one ID per
# number.
MATRIX = [
    *_ids("C", 22),
    *_ids("G", 11),
    *_ids("A", 16),
    *_ids("P", 24),
    *_ids("X", 16),
    *_ids("U", 16),
    *_ids("R", 19),
    *_ids("N", 5),
    *_ids("V", 4),
    *_ids("I", 9),
    *_ids("K", 12),
    *_ids("Z", 6),
    *_ids("F", 2),
    *_ids("S", 5),
]


HOLD = _ids("H", 27)
"""The hold switch's rows (``test_wf_hold.py``, ``core/test_hold.py``,
``runner/test_runner_relay.py``), beyond §8.2."""


def covered_ids(root: Path) -> set[str]:
    ids = set()
    for path in root.rglob("test_*.py"):
        for node in ast.walk(ast.parse(path.read_text(), str(path))):
            if isinstance(
                node, ast.FunctionDef | ast.AsyncFunctionDef
            ) and node.name.startswith("test_"):
                ids.update(node.name.split("_"))
    return ids


def test_every_matrix_row_has_a_test():
    covered = covered_ids(Path(__file__).parent)
    missing = [i for i in MATRIX if i not in covered]
    print("matrix rows without a test:", " ".join(missing) or "none")
    assert not missing, f"matrix rows without a test: {' '.join(missing)}"


def test_every_hold_row_has_a_test():
    covered = covered_ids(Path(__file__).parent)
    missing = [i for i in HOLD if i not in covered]
    assert not missing, f"hold rows without a test: {' '.join(missing)}"
