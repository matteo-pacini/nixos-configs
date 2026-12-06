"""A ``git`` that records argv and environment of every call, then runs
the real git."""

import shutil
from pathlib import Path


def install(root: Path) -> tuple[Path, Path]:
    """(directory to put first on PATH, directory of call records)."""
    bindir, logdir = root / "fakegit-bin", root / "fakegit-log"
    bindir.mkdir()
    logdir.mkdir()
    real, bash = shutil.which("git"), shutil.which("bash")
    script = bindir / "git"
    script.write_text(
        f"#!{bash}\n"
        f'n="{logdir}/$$.$RANDOM"\n'
        'printf "%s\\0" "$@" > "$n.argv"\n'
        'env -0 > "$n.env"\n'
        f'exec {real} "$@"\n'
    )
    script.chmod(0o755)
    return bindir, logdir


def calls(logdir: Path) -> list[tuple[list[str], dict[str, str]]]:
    out = []
    for argv in sorted(logdir.glob("*.argv")):
        args = argv.read_bytes().decode().split("\0")[:-1]
        env = dict(
            kv.split("=", 1)
            for kv in argv.with_suffix(".env").read_bytes().decode().split("\0")
            if "=" in kv
        )
        out.append((args, env))
    return out
