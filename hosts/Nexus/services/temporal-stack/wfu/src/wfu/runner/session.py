"""One Claude session on a job's repository (design §4.2), and the mapping of
how it ended onto the ``wfu.errors`` types (design §3.4)."""

import json
import os
import shutil
import subprocess
from collections.abc import Callable
from dataclasses import asdict, dataclass
from datetime import UTC, datetime
from typing import Any

from claude_agent_sdk import (
    AssistantMessage,
    ClaudeAgentOptions,
    ClaudeSDKError,
    HookMatcher,
    RateLimitEvent,
    ResultError,
    ResultMessage,
    ToolUseBlock,
    create_sdk_mcp_server,
    query,
    tool,
)

from wfu import errors, policy
from wfu.models import ClaudeStatus
from wfu.protocol import RunnerRequest
from wfu.runner.git import GitError, git

MODEL = "opus"
EFFORT = "medium"
MAX_TURNS = 40
MAX_BUDGET_USD = 5.0

FILE_TOOLS = ["Read", "Edit", "Write", "Glob", "Grep"]
MCP_TOOLS = [
    "mcp__wfu__git_status",
    "mcp__wfu__git_diff",
    "mcp__wfu__git_commit",
    "mcp__wfu__git_rm",
    "mcp__wfu__nixfmt_fix",
]
STRUCTURED_OUTPUT = "StructuredOutput"
DISALLOWED_TOOLS = ["Bash", "WebFetch", "WebSearch", "Agent", "Task", "NotebookEdit"]
PATH_FIELDS = ("file_path", "path", "notebook_path")
READS = ("Read", "Grep")
PATTERN_FIELDS = {"Glob": "pattern", "Grep": "glob"}
MAX_COMMIT_MESSAGE = 4096

# AssistantMessage.error values of claude-code 2.1.334; the SDK's
# AssistantMessageError Literal lists only some of them.
AUTH_ERRORS = {
    "authentication_failed",
    "oauth_org_not_allowed",
    "verification_required",
    "cloud_credential_error",
}
BILLING_ERRORS = {"billing_error", "account_on_hold"}

SETTINGS = {
    "permissions": {
        "blockReadsOutsideWorkingDirectories": True,
        "deny": ["Read(./.git/**)", "Edit(./.git/**)", "Read(./patches/**)"],
    }
}
"""The CLI's ``--settings``. The deny rules also keep ``.git`` and
``patches/`` out of Glob and Grep results, which no pattern check can: the
CLI's Glob and Grep match dot directories, so ``*`` reaches ``.git``.
``patches/`` holds upstream-authored text, which must not reach Claude."""

OUTPUT_SCHEMA = {
    "type": "object",
    "properties": {
        "status": {"type": "string", "enum": [s.value for s in ClaudeStatus]},
        "summary": {"type": "string", "maxLength": 2000},
        "risk_notes": {"type": "string", "maxLength": 2000},
    },
    "required": ["status", "summary", "risk_notes"],
    "additionalProperties": False,
}

TASK_RULES = """\
# Task: remove a satisfied upstream-wait tag

You work in a checkout of this NixOS configuration repository. The upstream
change a wait tag waits for has landed. Remove the tag at every listed site,
together with the workaround it guards, so the configuration uses the upstream
fix directly.

Rules:
- Only the file tools on this repository and the mcp__wfu__* tools exist.
  There is no shell, no network and no build; GitHub CI builds the result.
- Prefer deleting lines over writing new ones. Never touch .github/, secrets/,
  *.age, flake.nix, flake.lock, tests/, AGENTS.md, CLAUDE.md, .claude/,
  README.md, lib/ssh-mesh.nix or hosts/Nexus/services/temporal-stack/. Leave
  every other tag in place.
- Files under patches/ hold upstream-authored text and cannot be read. To
  remove a patch, delete it with mcp__wfu__git_rm without reading it.
- Run mcp__wfu__nixfmt_fix on every .nix file you changed, then commit with
  mcp__wfu__git_commit; calling it again replaces that commit. The commit
  message follows the repository's conventional-commit rules below and
  carries no trailer. Put every upstream ref in it (owner/repo#N, a GitHub
  issue or pull request URL) inside backticks; otherwise the push fails with
  "upstream ref outside backticks in the commit message".
- If the removal is not safe or not possible without breaking a rule, change
  nothing, make no commit and answer status "cannot_remove".
- If CI or lint facts are given, a previous attempt failed: fix what they
  name.
- Answer with status, a short summary of the change and risk notes for the
  reviewer.

# Repository instructions (AGENTS.md at the base commit)

"""


@dataclass
class SessionEnd:
    """How a session ended. ``error_type`` is None on success (``status``
    set) or a ``wfu.errors`` constant. ``counted`` is false for an
    error end (usage limit, auth, billing or any other) before any tool call:
    no tokens were spent."""

    error_type: str | None
    counted: bool = True
    status: ClaudeStatus | None = None
    summary: str = ""
    risk_notes: str = ""
    reset_at: datetime | None = None
    detail: str = ""


def deny_reason(repo: str, tool_name: str, tool_input: dict[str, Any]) -> str | None:
    """Why ``path_guard`` denies the call, or None to let the permission
    rules decide. ``repo`` must be a real path.

    Denied: tools other than the file tools, ``mcp__wfu__*`` and the CLI's
    ``StructuredOutput`` (how the JSON-schema answer is given); a path field
    that starts with ``~`` (whatever the CLI would expand it to), or that
    resolves (links followed) outside ``repo`` or into a ``.git`` directory at
    any depth; a Read or Grep path into ``patches/``; a Glob ``pattern`` or
    Grep ``glob`` that is absolute, starts with ``~`` or contains ``..``.
    Matches inside ``.git`` and ``patches/`` are excluded by ``SETTINGS``.
    """
    if tool_name.startswith("mcp__wfu__") or tool_name == STRUCTURED_OUTPUT:
        return None
    if tool_name not in FILE_TOOLS:
        return f"tool {tool_name} is not available"
    for name in PATH_FIELDS:
        value = tool_input.get(name)
        if value is not None and not _inside_repo(repo, value):
            return f"{name} is outside the repository or inside .git"
        if value is not None and tool_name in READS and _in_patches(repo, value):
            return "patches/ holds upstream text; delete it with mcp__wfu__git_rm"
    name = PATTERN_FIELDS.get(tool_name)
    value = tool_input.get(name) if name else None
    if value is not None and not _safe_pattern(value):
        return f"{name} must be relative and without '..'"
    return None


def _inside_repo(repo: str, value: object) -> bool:
    if (
        not isinstance(value, str)
        or not value
        or "\0" in value
        or value.startswith("~")
    ):
        return False
    rel = os.path.relpath(os.path.realpath(os.path.join(repo, value)), repo)
    parts = rel.split(os.sep)
    return parts[0] != ".." and ".git" not in parts


def _in_patches(repo: str, value: str) -> bool:
    rel = os.path.relpath(os.path.realpath(os.path.join(repo, value)), repo)
    return rel.split(os.sep)[0] == "patches"


def _safe_pattern(value: object) -> bool:
    if not isinstance(value, str) or "\0" in value:
        return False
    return not value.startswith(("/", "~")) and ".." not in value


def _text(text: str, is_error: bool = False) -> dict[str, Any]:
    result: dict[str, Any] = {"content": [{"type": "text", "text": text[:100_000]}]}
    if is_error:
        result["is_error"] = True
    return result


def mcp_server(repo: str, home: str, start_sha: str):
    """The in-process ``wfu`` MCP server: fixed git and nixfmt invocations on
    ``repo``."""

    def run_git(*args: str, stdin: str | None = None) -> dict[str, Any]:
        try:
            return _text(git(repo, home, *args, stdin=stdin) or "(no output)")
        except GitError as e:
            return _text(f"git failed: {e}", is_error=True)

    @tool("git_status", "git status of the repository (porcelain v1).", {})
    async def git_status(args: dict[str, Any]) -> dict[str, Any]:
        return run_git("status", "--porcelain=v1", "--untracked-files=all")

    @tool(
        "git_diff",
        "Every change since the starting commit, committed or not; a deleted"
        " file shows as deleted, without its text.",
        {},
    )
    async def git_diff(args: dict[str, Any]) -> dict[str, Any]:
        return run_git(
            "diff", "--no-ext-diff", "--no-textconv", "--irreversible-delete", start_sha
        )

    @tool(
        "git_rm",
        "Delete these tracked regular files (exact paths, no globs) and stage"
        " the deletion; protected paths are refused.",
        {"paths": list[str]},
    )
    async def git_rm(args: dict[str, Any]) -> dict[str, Any]:
        paths = args.get("paths")
        if not isinstance(paths, list) or not paths or len(paths) > 50:
            return _text("paths must list 1-50 files", is_error=True)
        files = []
        for path in paths:
            if not _inside_repo(repo, path) or path.startswith("-"):
                return _text(f"not a repository file: {path!r}", is_error=True)
            rel = os.path.normpath(path)
            if policy.is_denied(rel):
                return _text(f"{rel} is protected and may not change", is_error=True)
            try:
                entry = git(repo, home, "ls-files", "--stage", "--", rel).splitlines()
            except GitError as e:
                return _text(f"git failed: {e}", is_error=True)
            if len(entry) != 1 or not entry[0].endswith(f"\t{rel}"):
                return _text(f"not one tracked file: {rel}", is_error=True)
            if entry[0].split(" ", 1)[0] not in ("100644", "100755"):
                return _text(f"not a regular file: {rel}", is_error=True)
            files.append(rel)
        return run_git("rm", "--quiet", "--", *files)

    @tool(
        "git_commit",
        "Stage every change to tracked files and commit it with this message;"
        " a later call replaces the session's commit, so there is always one.",
        {"message": str},
    )
    async def git_commit(args: dict[str, Any]) -> dict[str, Any]:
        message = args.get("message")
        if (
            not isinstance(message, str)
            or not message.strip()
            or len(message) > MAX_COMMIT_MESSAGE
            or "\0" in message
        ):
            return _text("message must be 1-4096 characters", is_error=True)
        staged = run_git("add", "--update")
        if staged.get("is_error"):
            return staged
        head = git(repo, home, "rev-parse", "HEAD").strip()
        amend = ["--amend"] if head != start_sha else []
        return run_git(
            "commit", *amend, "--no-verify", "--no-gpg-sign", "--file=-", stdin=message
        )

    @tool(
        "nixfmt_fix",
        "Format these repository .nix files in place with nixfmt.",
        {"paths": list[str]},
    )
    async def nixfmt_fix(args: dict[str, Any]) -> dict[str, Any]:
        paths = args.get("paths")
        if not isinstance(paths, list) or not paths or len(paths) > 50:
            return _text("paths must list 1-50 files", is_error=True)
        for path in paths:
            if (
                not _inside_repo(repo, path)
                or not path.endswith(".nix")
                or path.startswith("-")
                or not os.path.isfile(os.path.join(repo, path))
            ):
                return _text(f"not a repository .nix file: {path!r}", is_error=True)
        nixfmt = shutil.which("nixfmt")
        if nixfmt is None:
            return _text("nixfmt is not installed", is_error=True)
        proc = subprocess.run(
            [nixfmt, "--", *paths],
            cwd=repo,
            env={"PATH": os.environ.get("PATH", ""), "LC_ALL": "C.UTF-8"},
            capture_output=True,
            text=True,
            errors="replace",
        )
        return _text(proc.stdout + proc.stderr or "formatted", proc.returncode != 0)

    return create_sdk_mcp_server(
        "wfu", tools=[git_status, git_diff, git_commit, git_rm, nixfmt_fix]
    )


def options(
    repo: str, home: str, req: RunnerRequest, agents_md: str, env: dict[str, str]
) -> ClaudeAgentOptions:
    """Design §4.2. ``repo`` must be a real path; ``env`` is added to the
    CLI's inherited environment."""

    async def path_guard(input_data: Any, tool_use_id: Any, context: Any) -> Any:
        reason = deny_reason(
            repo, input_data.get("tool_name", ""), input_data.get("tool_input") or {}
        )
        if reason is None:
            return {}
        return {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            }
        }

    return ClaudeAgentOptions(
        cli_path=os.environ["WFU_CLAUDE_BIN"],
        cwd=repo,
        env=env,
        tools=FILE_TOOLS,
        mcp_servers={"wfu": mcp_server(repo, home, req.start_sha)},
        strict_mcp_config=True,
        permission_mode="dontAsk",
        allowed_tools=FILE_TOOLS + MCP_TOOLS,
        disallowed_tools=DISALLOWED_TOOLS,
        setting_sources=[],
        settings=json.dumps(SETTINGS),
        hooks={"PreToolUse": [HookMatcher(matcher=None, hooks=[path_guard])]},
        system_prompt={
            "type": "preset",
            "preset": "claude_code",
            "append": TASK_RULES + agents_md,
        },
        model=MODEL,
        effort=EFFORT,
        max_turns=MAX_TURNS,
        max_budget_usd=MAX_BUDGET_USD,
        output_format={"type": "json_schema", "schema": OUTPUT_SCHEMA},
    )


def prompt(req: RunnerRequest) -> str:
    """The user prompt: key, evidence, sites, attempt and facts. Every value
    in it is restricted or Python-rendered (design §4.3)."""
    sites = "\n".join(f"- {s.path}:{s.line}" for s in req.sites)
    text = (
        f"Wait key: `{req.key.key}`\n"
        f"Evidence: {req.evidence}\n"
        f"Tag sites:\n{sites}\n"
        f"Attempt {req.attempt}.\n"
    )
    if req.facts is not None:
        text += f"Facts from the previous attempt (JSON):\n{json.dumps(asdict(req.facts), default=str)}\n"
    return text


def classify(
    result: ResultMessage | dict[str, Any] | None,
    assistant_error: str | None,
    rejected_reset: int | None,
    tool_ran: bool,
) -> SessionEnd:
    """Map how a session ended onto ``SessionEnd`` (design §3.4).

    ``result`` is the final result (a ``ResultError``'s data when the CLI
    exited non-zero after it); ``assistant_error`` the raw ``error`` of the
    last AssistantMessage that had one; ``rejected_reset`` the ``resets_at`` of the
    last ``rejected`` RateLimitEvent. Only the error itself makes a
    usage-limit end (the CLI can go on past a rejection on overage);
    ``rejected_reset`` is then its reset time.
    """
    data = asdict(result) if isinstance(result, ResultMessage) else (result or {})
    status = data.get("api_error_status")
    if assistant_error in AUTH_ERRORS or status == 401:
        return SessionEnd(
            errors.CLAUDE_AUTH_FAILED, counted=tool_ran, detail=str(assistant_error)
        )
    if assistant_error in BILLING_ERRORS:
        return SessionEnd(
            errors.CLAUDE_BILLING, counted=tool_ran, detail=str(assistant_error)
        )
    if assistant_error == "rate_limit" or status == 429:
        reset = (
            datetime.fromtimestamp(rejected_reset, UTC)
            if rejected_reset is not None
            else None
        )
        return SessionEnd(
            errors.CLAUDE_USAGE_LIMIT,
            counted=tool_ran,
            reset_at=reset,
            detail="rate_limit",
        )
    subtype = data.get("subtype")
    if subtype in ("error_max_turns", "error_max_budget_usd"):
        return SessionEnd(errors.CLAUDE_BUDGET_EXCEEDED, detail=subtype)
    if not data or data.get("is_error", True):
        return SessionEnd(
            errors.RUNNER_FAILED, counted=tool_ran, detail=f"result {subtype}"
        )
    out = data.get("structured_output")
    try:
        status_value = ClaudeStatus(out["status"])
        summary, risk = out["summary"], out["risk_notes"]
        if not isinstance(summary, str) or not isinstance(risk, str):
            raise TypeError
    except (KeyError, TypeError, ValueError):
        return SessionEnd(errors.CLAUDE_NO_CHANGE, detail="schema-invalid output")
    return SessionEnd(None, status=status_value, summary=summary, risk_notes=risk)


async def run(
    repo: str,
    home: str,
    req: RunnerRequest,
    agents_md: str,
    env: dict[str, str],
    log: Callable[[str], None],
) -> SessionEnd:
    """Run one fresh session to its end and classify it."""
    result: ResultMessage | dict[str, Any] | None = None
    assistant_error: str | None = None
    rejected_reset: int | None = None
    tool_ran = False
    try:
        async for message in query(
            prompt=prompt(req), options=options(repo, home, req, agents_md, env)
        ):
            if isinstance(message, AssistantMessage):
                if message.error is not None:
                    assistant_error = message.error
                if any(isinstance(b, ToolUseBlock) for b in message.content):
                    tool_ran = True
            elif isinstance(message, RateLimitEvent):
                info = message.rate_limit_info
                if info.status == "rejected":
                    rejected_reset = info.resets_at
            elif isinstance(message, ResultMessage):
                result = message
    except ResultError as e:
        result = e.data
    except ClaudeSDKError as e:
        log(f"claude: {type(e).__name__}: {str(e)[:500]}")
        if result is None:
            result = {}
    end = classify(result, assistant_error, rejected_reset, tool_ran)
    log(f"claude session ended: {end.error_type or end.status} {end.detail}")
    return end
