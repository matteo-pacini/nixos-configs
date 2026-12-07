"""git for the runner and its MCP tools: argv lists only, no shell, and no
configuration or hook from outside the job's own repository."""

import os
import subprocess

BOT_NAME = "wait-for-upstream"
BOT_EMAIL = "wait-for-upstream@localhost"

HARDENING = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"]
"""Passed to every git call; the clone also stores them in its config."""


class GitError(Exception):
    """git exited non-zero; the message is git's stderr, cut to 200 chars."""


def env(home: str) -> dict[str, str]:
    """The environment of every git process (and of the Claude CLI's own git
    calls): no system or global config, no prompts, pathspecs taken
    literally (no globs or ``:(magic)``), the bot identity."""
    return {
        "PATH": os.environ.get("PATH", ""),
        "HOME": home,
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_LITERAL_PATHSPECS": "1",
        "LC_ALL": "C",
        "GIT_AUTHOR_NAME": BOT_NAME,
        "GIT_AUTHOR_EMAIL": BOT_EMAIL,
        "GIT_COMMITTER_NAME": BOT_NAME,
        "GIT_COMMITTER_EMAIL": BOT_EMAIL,
    }


def git(cwd: str, home: str, *args: str, stdin: str | None = None) -> str:
    """Run ``git <HARDENING> <args>`` in ``cwd`` and return its stdout.

    Raises GitError on a non-zero exit.
    """
    proc = subprocess.run(
        ["git", *HARDENING, *args],
        cwd=cwd,
        env=env(home),
        input=stdin,
        capture_output=True,
        text=True,
        errors="replace",
    )
    if proc.returncode != 0:
        raise GitError(proc.stderr.strip()[:200])
    return proc.stdout
