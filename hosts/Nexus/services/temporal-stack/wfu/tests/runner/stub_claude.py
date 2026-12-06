"""A stand-in for the claude CLI that speaks the Agent SDK's stream-json
control protocol and plays a scripted scenario.

Environment: ``STUB_SCENARIO`` (a JSON list of steps), ``STUB_LOG`` (JSON
lines appended: the invocation, then every hook and MCP response). Like the
real CLI, it writes a transcript under ``CLAUDE_CONFIG_DIR``.

Steps, run after the first user message:
  {"emit": {...}}             print a message; ``session_id`` filled in
  {"assistant": [blocks], "error": e?}   an assistant message
  {"result": {...}}           a result message over success defaults
  {"hook": {"tool_name", "tool_input"}}  call the PreToolUse hook, log reply
  {"mcp": {"tool", "args"}}   call a tool of the "wfu" SDK MCP server, log reply
  {"write": {"path", "content", "repeat"?}}  write a file under the cwd (an
                              Edit), ``content`` repeated ``repeat`` times
  {"sleep": seconds}
  {"exit": code}
Without an exit step the stub waits for stdin EOF and exits 0.
"""

import json
import os
import sys
import time

SESSION = "00000000-0000-4000-8000-000000000001"


def out(message: dict) -> None:
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def log(entry: dict) -> None:
    with open(os.environ["STUB_LOG"], "a") as f:
        f.write(json.dumps(entry) + "\n")


class Stdin:
    def __init__(self) -> None:
        self.pending: list[dict] = []

    def next(self) -> dict | None:
        line = sys.stdin.readline()
        return json.loads(line) if line else None

    def response(self, request_id: str) -> dict:
        while True:
            message = self.next()
            if message is None:
                sys.exit(0)
            if (
                message.get("type") == "control_response"
                and message["response"]["request_id"] == request_id
            ):
                return message["response"]
            self.pending.append(message)


counter = 0


def control(stdin: Stdin, request: dict) -> dict:
    global counter
    counter += 1
    request_id = f"stub_{counter}"
    out({"type": "control_request", "request_id": request_id, "request": request})
    return stdin.response(request_id)


def mcp(stdin: Stdin, method: str, params: dict, notify: bool = False) -> dict:
    message = {"jsonrpc": "2.0", "method": method, "params": params}
    if not notify:
        message["id"] = counter + 1
    reply = control(
        stdin, {"subtype": "mcp_message", "server_name": "wfu", "message": message}
    )
    return reply.get("response", {}).get("mcp_response", {})


def main() -> None:
    if sys.argv[1:] == ["-v"]:
        print("2.1.334 (Claude Code)")
        return
    log(
        {
            "argv": sys.argv[1:],
            "pid": os.getpid(),
            "cwd": os.getcwd(),
            "env": {
                k: os.environ.get(k)
                for k in ("HOME", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CONFIG_DIR")
            },
        }
    )
    config = os.environ.get("CLAUDE_CONFIG_DIR")
    if config:
        os.makedirs(os.path.join(config, "projects"), exist_ok=True)
        with open(os.path.join(config, "projects", "session.jsonl"), "w") as f:
            f.write("{}\n")
    steps = json.loads(os.environ["STUB_SCENARIO"])
    stdin = Stdin()
    hook_id = None
    mcp_ready = False
    while True:
        message = stdin.next()
        if message is None:
            return
        if message.get("type") == "control_request":
            request = message["request"]
            if request["subtype"] == "initialize":
                hooks = request.get("hooks") or {}
                hook_id = (
                    hooks["PreToolUse"][0]["hookCallbackIds"][0] if hooks else None
                )
            out(
                {
                    "type": "control_response",
                    "response": {
                        "subtype": "success",
                        "request_id": message["request_id"],
                        "response": {},
                    },
                }
            )
        elif message.get("type") == "user":
            break
    out({"type": "system", "subtype": "init", "session_id": SESSION, "uuid": "u0"})
    for step in steps:
        if "emit" in step:
            out({"session_id": SESSION, "uuid": "u", **step["emit"]})
        elif "assistant" in step:
            msg = {
                "type": "assistant",
                "session_id": SESSION,
                "uuid": "u",
                "message": {"model": "stub", "content": step["assistant"]},
            }
            if "error" in step:
                msg["error"] = step["error"]
            out(msg)
        elif "result" in step:
            out(
                {
                    "type": "result",
                    "subtype": "success",
                    "duration_ms": 1,
                    "duration_api_ms": 1,
                    "is_error": False,
                    "num_turns": 1,
                    "session_id": SESSION,
                    **step["result"],
                }
            )
        elif "hook" in step:
            reply = control(
                stdin,
                {
                    "subtype": "hook_callback",
                    "callback_id": hook_id,
                    "tool_use_id": "t",
                    "input": {
                        "hook_event_name": "PreToolUse",
                        "session_id": SESSION,
                        "transcript_path": "",
                        "cwd": os.getcwd(),
                        "tool_use_id": "t",
                        **step["hook"],
                    },
                },
            )
            log({"hook": step["hook"], "reply": reply.get("response")})
        elif "mcp" in step:
            if not mcp_ready:
                mcp(
                    stdin,
                    "initialize",
                    {
                        "protocolVersion": "2025-06-18",
                        "capabilities": {},
                        "clientInfo": {"name": "stub", "version": "0"},
                    },
                )
                mcp(stdin, "notifications/initialized", {}, notify=True)
                mcp_ready = True
            reply = mcp(
                stdin,
                "tools/call",
                {"name": step["mcp"]["tool"], "arguments": step["mcp"]["args"]},
            )
            log({"mcp": step["mcp"]["tool"], "reply": reply})
        elif "write" in step:
            with open(step["write"]["path"], "w") as f:
                f.write(step["write"]["content"] * step["write"].get("repeat", 1))
        elif "sleep" in step:
            time.sleep(step["sleep"])
        elif "exit" in step:
            sys.exit(step["exit"])
    while stdin.next() is not None:
        pass


main()
