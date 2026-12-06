"""A bare git remote with a work clone that plays the owner and the bot."""

import os
import shutil
import subprocess
import tempfile
from pathlib import Path

OWNER = ("Owner", "owner@example.com")


def _env(who: tuple[str, str], ts: int) -> dict[str, str]:
    return os.environ | {
        "GIT_AUTHOR_NAME": who[0],
        "GIT_AUTHOR_EMAIL": who[1],
        "GIT_COMMITTER_NAME": who[0],
        "GIT_COMMITTER_EMAIL": who[1],
        "GIT_AUTHOR_DATE": f"@{ts} +0000",
        "GIT_COMMITTER_DATE": f"@{ts} +0000",
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_CONFIG_NOSYSTEM": "1",
    }


class Remote:
    def __init__(self, root: Path) -> None:
        self.bare = root / "remote.git"
        self.work = root / "work"
        self.ts = 1_700_000_000
        self.git("init", "-q", "--bare", "-b", "master", str(self.bare), cwd=root)
        self.git("config", "core.logAllRefUpdates", "always", cwd=self.bare)
        self.git("clone", "-q", str(self.bare), str(self.work), cwd=root)

    def git(
        self,
        *args: str,
        cwd: Path | None = None,
        who: tuple[str, str] = OWNER,
        input: str | None = None,
        committer: tuple[str, str] | None = None,
    ) -> str:
        self.ts += 60
        env = _env(who, self.ts)
        if committer:
            env |= {
                "GIT_COMMITTER_NAME": committer[0],
                "GIT_COMMITTER_EMAIL": committer[1],
            }
        return subprocess.run(
            ["git", *args],
            cwd=cwd or self.work,
            env=env,
            check=True,
            capture_output=True,
            text=True,
            input=input,
        ).stdout.strip()

    def commit(
        self,
        branch: str,
        files: dict[str, str | None],
        message: str = "chore(test): change",
        who: tuple[str, str] = OWNER,
        base: str | None = None,
        mode: str | None = None,
        committer: tuple[str, str] | None = None,
    ) -> str:
        """Commit ``files`` (None deletes) on ``branch`` (created at ``base``
        or master) and push it; the new SHA."""
        heads = self.git("ls-remote", "--heads", "origin", branch)
        if heads:
            self.git("fetch", "-q", "origin", branch)
            self.git("checkout", "-q", "-B", branch, "FETCH_HEAD")
        elif base or self.head("master"):
            self.git("fetch", "-q", "origin")
            self.git("checkout", "-q", "-B", branch, base or "origin/master")
        else:
            self.git("checkout", "-q", "--orphan", branch)
        for path, text in files.items():
            p = self.work / path
            if text is None:
                self.git("rm", "-q", path)
                continue
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(text)
            self.git("add", path)
            if mode:
                self.git("update-index", f"--chmod={mode}", path)
        self.git(
            "commit", "-q", "--allow-empty", "-m", message, who=who, committer=committer
        )
        self.git("push", "-q", "-f", "origin", f"HEAD:refs/heads/{branch}")
        return self.git("rev-parse", "HEAD")

    def head(self, branch: str) -> str | None:
        out = self.git("ls-remote", "--heads", "origin", branch)
        return out.split()[0] if out else None

    def delete(self, branch: str) -> None:
        self.git("push", "-q", "origin", f":refs/heads/{branch}")

    def ref_updates(self) -> int:
        """Pushes received by the bare remote (its reflog length)."""
        logs = self.bare / "logs" / "refs" / "heads"
        return sum(
            len(p.read_text().splitlines()) for p in logs.rglob("*") if p.is_file()
        )

    def diff(
        self,
        start: str,
        files: dict[str, str | None],
        symlinks: dict[str, str] | None = None,
    ) -> str:
        """What Claude would return: ``git diff`` of ``files`` edited at
        ``start``."""
        with tempfile.TemporaryDirectory() as tmp:
            wt = Path(tmp) / "wt"
            self.git("fetch", "-q", "origin", "+refs/heads/*:refs/remotes/origin/*")
            self.git("worktree", "add", "-q", "--detach", str(wt), start)
            try:
                for path, text in files.items():
                    if text is None:
                        (wt / path).unlink()
                    else:
                        (wt / path).parent.mkdir(parents=True, exist_ok=True)
                        (wt / path).write_text(text)
                for path, target in (symlinks or {}).items():
                    (wt / path).unlink(missing_ok=True)
                    os.symlink(target, wt / path)
                self.git("add", "-A", cwd=wt)
                return subprocess.run(
                    [
                        "git",
                        "diff",
                        "--cached",
                        "--binary",
                        "--no-ext-diff",
                        "--no-textconv",
                    ],
                    cwd=wt,
                    capture_output=True,
                    text=True,
                    check=True,
                    env=_env(OWNER, 0),
                ).stdout
            finally:
                self.git("worktree", "remove", "--force", str(wt))

    def q(self, *args: str) -> str:
        """A read-only git command on the bare remote."""
        return self.git(*args, cwd=self.bare)

    def show(self, rev: str, path: str) -> str:
        return self.q("show", f"{rev}:{path}")


def bot(email: str) -> tuple[str, str]:
    return ("wfu-test[bot]", email)


def cleanup(root: Path) -> None:
    shutil.rmtree(root, ignore_errors=True)
