"""claude-runner: serves one ``wfu.protocol`` connection on stdin/stdout.

Started by ``claude-runner@.service`` with the accepted socket as stdin and
stdout (stderr goes to the journal). Environment: ``STATE_DIRECTORY`` (the
lock and ``jobs/``), ``WFU_CLAUDE_BIN`` (the claude-code CLI),
``CREDENTIALS_DIRECTORY`` with ``claude-oauth`` when the OAuth token is used
(otherwise the CLI's inherited environment must authenticate it).
"""

import asyncio
import fcntl
import json
import os
import re
import shutil
import signal
import struct
import sys
import threading
from dataclasses import asdict
from datetime import datetime
from typing import Any

from temporalio.converter import value_to_type

from wfu import errors, protocol, timing
from wfu.models import ClaudeStatus
from wfu.protocol import Failure, Progress, Result, RunnerRequest
from wfu.runner import session
from wfu.runner.git import GitError, git
from wfu.runner.git import env as git_env

SHA = re.compile(r"[0-9a-f]{40}")
JOB_ID = re.compile(r"[0-9a-f-]{1,64}")
DETAIL_DROP = re.compile(r"[^ -~]")


def log(line: str) -> None:
    print(line, file=sys.stderr, flush=True)


def kill_group() -> None:
    """Kill this process group: the runner and the CLI it started."""
    os.killpg(0, signal.SIGKILL)


class Channel:
    """The connection: buffered reads from fd 0, whole-line writes to fd 1.

    Once the request and bundle are read, ``watch`` treats any further input,
    EOF or error from the relay as the end of the job, until ``finish``.
    """

    def __init__(self) -> None:
        self._buf = b""
        self._write_lock = threading.Lock()
        self._finished = threading.Event()

    def _fill(self) -> bool:
        chunk = os.read(0, 1 << 20)
        self._buf += chunk
        return bool(chunk)

    def read_line(self, limit: int) -> bytes:
        """One ``\\n``-terminated line without its newline; ValueError when
        it is longer than ``limit`` or EOF comes first."""
        while b"\n" not in self._buf:
            if len(self._buf) > limit or not self._fill():
                raise ValueError("request line too long or truncated")
        line, _, self._buf = self._buf.partition(b"\n")
        if len(line) > limit:
            raise ValueError("request line too long")
        return line

    def read_exact(self, n: int) -> bytes:
        """Exactly ``n`` bytes; ValueError on EOF first."""
        parts, have = [self._buf[:n]], len(self._buf[:n])
        self._buf = self._buf[n:]
        while have < n:
            chunk = os.read(0, min(n - have, 1 << 20))
            if not chunk:
                raise ValueError("bundle frame truncated")
            parts.append(chunk)
            have += len(chunk)
        return b"".join(parts)

    def send(self, line: Progress | Result | Failure) -> None:
        """Write one NDJSON line; a write error means the relay is gone."""
        data = (json.dumps(asdict(line), default=_json_default) + "\n").encode()
        with self._write_lock:
            try:
                view = memoryview(data)
                while view:
                    view = view[os.write(1, view) :]
            except OSError:
                kill_group()

    def finish(self, line: Result | Failure) -> None:
        """Send the final line; the relay closing after it is not a kill."""
        self._finished.set()
        self.send(line)

    def watch(self) -> None:
        """Start the thread that kills the job on EOF, HUP or stray input."""

        def run() -> None:
            try:
                os.read(0, 1)
            finally:
                if not self._finished.is_set():
                    log("relay disconnected; killing the job")
                    kill_group()

        threading.Thread(target=run, daemon=True).start()


def _json_default(value: Any) -> Any:
    if isinstance(value, datetime):
        return value.isoformat()
    raise TypeError(type(value).__name__)


def read_request(ch: Channel) -> tuple[RunnerRequest, bytes]:
    """The request line and bundle frame, validated; ValueError otherwise."""
    raw = json.loads(ch.read_line(protocol.MAX_REQUEST_LINE))
    req = value_to_type(RunnerRequest, raw)
    if (
        req.version != protocol.VERSION
        or not JOB_ID.fullmatch(req.job_id)
        or not SHA.fullmatch(req.start_sha)
        or not SHA.fullmatch(req.base_sha)
        or not 1 <= req.attempt <= timing.MAX_ATTEMPTS
        or not req.sites
    ):
        raise ValueError("invalid request")
    (size,) = struct.unpack(">Q", ch.read_exact(protocol.BUNDLE_LENGTH_BYTES))
    if size > protocol.MAX_BUNDLE:
        raise ValueError("bundle too large")
    return req, ch.read_exact(size)


def failure(error_type: str, sessions: int, detail: str, **kw: Any) -> Failure:
    return Failure(
        type="failure",
        error_type=error_type,
        sessions_started=sessions,
        detail=DETAIL_DROP.sub("", detail)[:200],
        **kw,
    )


class Heartbeat:
    """Sends ``Progress`` every ``timing.RUNNER_HEARTBEAT`` until stopped."""

    def __init__(self, ch: Channel) -> None:
        self.sessions = 0
        self._ch = ch
        self._stop = threading.Event()
        threading.Thread(target=self._run, daemon=True).start()

    def beat(self) -> None:
        self._ch.send(Progress(type="progress", sessions_started=self.sessions))

    def _run(self) -> None:
        while not self._stop.wait(timing.RUNNER_HEARTBEAT.total_seconds()):
            self.beat()

    def stop(self) -> None:
        self._stop.set()


def claude_env(home: str) -> dict[str, str]:
    """The CLI's added environment; OSError when the OAuth credential is
    configured but unreadable."""
    env = git_env(home)
    del env["PATH"]
    # Inside the job home, so the CLI's config and transcripts go with the job.
    env["CLAUDE_CONFIG_DIR"] = os.path.join(home, ".claude")
    creds = os.environ.get("CREDENTIALS_DIRECTORY")
    if creds:
        with open(os.path.join(creds, "claude-oauth")) as f:
            env["CLAUDE_CODE_OAUTH_TOKEN"] = f.read().strip()
    return env


def run_job(
    hb: Heartbeat, job: str, req: RunnerRequest, bundle: bytes
) -> Result | Failure:
    """Fetch the bundle, run Claude, collect the committed diff. Called with the lock
    held and ``job`` empty."""
    repo, home = os.path.join(job, "repo"), os.path.join(job, "home")
    os.makedirs(home)
    bundle_path = os.path.join(job, "repo.bundle")
    with open(bundle_path, "wb") as f:
        f.write(bundle)
    try:
        git(job, home, "init", "--quiet", repo)
        git(repo, home, "config", "core.hooksPath", "/dev/null")
        git(repo, home, "config", "core.fsmonitor", "false")
        # Every ref, not clone's refs/heads/*: core bundles refs/remotes/origin/*.
        git(
            repo,
            home,
            "fetch",
            "--quiet",
            "--no-tags",
            "--update-head-ok",
            bundle_path,
            "+refs/*:refs/*",
        )
        git(repo, home, "checkout", "--quiet", "--detach", req.start_sha)
        git(repo, home, "cat-file", "-e", f"{req.base_sha}^{{commit}}")
    except GitError as e:
        return failure(errors.RUNNER_FAILED, 0, f"bundle: {e}")
    try:
        agents_md = git(repo, home, "show", f"{req.base_sha}:AGENTS.md")
    except GitError:
        agents_md = ""
    repo = os.path.realpath(repo)
    try:
        env = claude_env(home)
    except OSError as e:
        return failure(errors.CLAUDE_AUTH_FAILED, 0, f"claude-oauth: {e.strerror}")

    hb.sessions = 1
    hb.beat()
    end = asyncio.run(session.run(repo, home, req, agents_md, env, log))
    sessions = 1 if end.counted else 0
    if end.error_type is not None:
        return failure(end.error_type, sessions, end.detail, reset_at=end.reset_at)

    diff = message = ""
    if end.status is ClaudeStatus.REMOVED:
        try:
            diff = git(
                repo,
                home,
                "diff",
                "--no-ext-diff",
                "--no-textconv",
                "--binary",
                req.start_sha,
                "HEAD",
            )
            if diff:
                message = git(repo, home, "log", "-1", "--format=%B").strip()
        except GitError as e:
            return failure(errors.RUNNER_FAILED, sessions, f"diff: {e}")
        if not diff:
            return failure(
                errors.CLAUDE_NO_CHANGE, sessions, "removed without a commit"
            )
        if len(json.dumps(diff)) > protocol.MAX_DIFF:
            return failure(
                errors.POLICY_VIOLATION,
                sessions,
                "JSON-encoded diff over protocol.MAX_DIFF",
            )
    return Result(
        type="result",
        status=end.status,
        diff=diff,
        message=message,
        summary=end.summary,
        risk_notes=end.risk_notes,
        sessions_started=sessions,
    )


def main() -> None:
    if os.getpgrp() != os.getpid():
        os.setpgid(0, 0)
    state = os.environ["STATE_DIRECTORY"]
    ch = Channel()
    ch.send(Progress(type="progress", sessions_started=0))
    try:
        req, bundle = read_request(ch)
    except (ValueError, TypeError, KeyError) as e:
        ch.send(failure(errors.RUNNER_FAILED, 0, f"request: {e}"))
        return
    ch.watch()

    lock = open(os.path.join(state, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        ch.finish(failure(errors.RUNNER_BUSY, 0, "another job holds the lock"))
        return
    jobs = os.path.join(state, "jobs")
    shutil.rmtree(jobs, ignore_errors=True)
    job = os.path.join(jobs, req.job_id)
    os.makedirs(job)

    hb = Heartbeat(ch)
    try:
        line = run_job(hb, job, req, bundle)
    except Exception as e:  # noqa: BLE001 - any crash still answers the relay
        log(f"runner crashed: {e!r}")
        line = failure(errors.RUNNER_FAILED, hb.sessions, f"crash: {type(e).__name__}")
    hb.stop()
    shutil.rmtree(jobs, ignore_errors=True)
    ch.finish(line)
