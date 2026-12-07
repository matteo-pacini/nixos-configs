import tempfile
from collections.abc import Iterator
from pathlib import Path

import pytest
from runner_harness import core, runner, source, stub_cli  # noqa: F401


@pytest.fixture
def runner_socket() -> Iterator[Path]:
    """A path for a fake runner's socket in a new directory under /tmp, not
    tmp_path: an AF_UNIX path is at most 107 bytes, which tmp_path under a
    long TMPDIR exceeds."""
    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        yield Path(d) / "runner.sock"
