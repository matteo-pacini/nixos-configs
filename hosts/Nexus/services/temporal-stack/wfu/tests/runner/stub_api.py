"""A loopback stand-in for the Anthropic Messages API that answers each
``POST /v1/messages`` with the next scripted assistant turn, streamed as SSE
the way the API does, and records every request."""

import json
from dataclasses import dataclass, field

from aiohttp import web


@dataclass
class StubApi:
    """``turns`` are lists of content blocks (``text`` or ``tool_use``), or
    ``{"status", "body", "headers"?}`` for an HTTP error answer; once they run out, every
    answer is a plain text end_turn. ``requests`` holds
    (method, path, JSON body or None) for every request received."""

    turns: list[list[dict] | dict]
    requests: list[tuple[str, str, dict | None]] = field(default_factory=list)

    def messages(self) -> list[dict]:
        return [b for m, p, b in self.requests if p.startswith("/v1/messages") and b]

    async def handle(self, request: web.Request) -> web.StreamResponse:
        body = await request.json() if request.can_read_body else None
        self.requests.append((request.method, request.path, body))
        if request.method != "POST" or not request.path.startswith("/v1/messages"):
            return web.json_response({})
        if request.path.endswith("/count_tokens"):
            return web.json_response({"input_tokens": 1})
        blocks = self.turns.pop(0) if self.turns else [{"type": "text", "text": "done"}]
        if isinstance(blocks, dict):
            return web.json_response(
                blocks["body"], status=blocks["status"], headers=blocks.get("headers")
            )
        stop = (
            "tool_use" if any(b["type"] == "tool_use" for b in blocks) else "end_turn"
        )
        if not body.get("stream"):
            return web.json_response(_message(body, blocks, stop))
        resp = web.StreamResponse(headers={"content-type": "text/event-stream"})
        await resp.prepare(request)
        for event, data in _events(body, blocks, stop):
            await resp.write(f"event: {event}\ndata: {json.dumps(data)}\n\n".encode())
        await resp.write_eof()
        return resp

    async def start(self) -> tuple[web.AppRunner, str]:
        app = web.Application(client_max_size=64 << 20)
        app.router.add_route("*", "/{tail:.*}", self.handle)
        runner = web.AppRunner(app)
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", 0)
        await site.start()
        port = runner.addresses[0][1]
        return runner, f"http://127.0.0.1:{port}"


USAGE = {"input_tokens": 1, "output_tokens": 1}


def _message(body: dict, blocks: list[dict], stop: str) -> dict:
    return {
        "id": "msg_stub",
        "type": "message",
        "role": "assistant",
        "model": body.get("model", "stub"),
        "content": blocks,
        "stop_reason": stop,
        "stop_sequence": None,
        "usage": USAGE,
    }


def _events(body: dict, blocks: list[dict], stop: str):
    start = _message(body, [], None)
    yield "message_start", {"type": "message_start", "message": start}
    for i, block in enumerate(blocks):
        if block["type"] == "tool_use":
            empty = {**block, "input": {}}
            delta = {
                "type": "input_json_delta",
                "partial_json": json.dumps(block["input"]),
            }
        else:
            empty = {"type": "text", "text": ""}
            delta = {"type": "text_delta", "text": block["text"]}
        yield (
            "content_block_start",
            {"type": "content_block_start", "index": i, "content_block": empty},
        )
        yield (
            "content_block_delta",
            {"type": "content_block_delta", "index": i, "delta": delta},
        )
        yield "content_block_stop", {"type": "content_block_stop", "index": i}
    yield (
        "message_delta",
        {
            "type": "message_delta",
            "delta": {"stop_reason": stop, "stop_sequence": None},
            "usage": USAGE,
        },
    )
    yield "message_stop", {"type": "message_stop"}
