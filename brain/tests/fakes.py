"""Offline test doubles: a fake Ollama served through httpx.MockTransport."""

from __future__ import annotations

import asyncio
import json

import httpx

from orion_brain.ollama import OllamaClient

MODEL = "qwen3.5:9b-nvfp4"


class FakeOllama:
    def __init__(
        self,
        *,
        replies: list[list[str]] | None = None,
        json_replies: list[str] | None = None,
        ps_seq: list[list[dict] | None] | None = None,
        down: bool = False,
        delay_s: float = 0.0,
        error: str | None = None,
        version: str = "0.40.24",
        tags: tuple[str, ...] = (MODEL,),
        tool_replies: list | None = None,
    ) -> None:
        # Each entry is a list of ToolCall (streamed as message.tool_calls) or None (plain text reply).
        self.tool_replies = list(tool_replies) if tool_replies else []
        self.replies = list(replies) if replies else [["Hello."]]
        self.json_replies = list(json_replies) if json_replies else ["{}"]
        self.ps_seq = list(ps_seq) if ps_seq else [[]]
        self.down = down
        self.delay_s = delay_s
        self.error = error
        self.version = version
        self.tags = tags
        self.requests: list[httpx.Request] = []

    @staticmethod
    def _take(seq: list):
        return seq.pop(0) if len(seq) > 1 else seq[0]

    def transport(self) -> httpx.MockTransport:
        return httpx.MockTransport(self._handle)

    def chat_bodies(self) -> list[dict]:
        return [
            json.loads(r.content)
            for r in self.requests
            if r.url.path == "/api/chat"
        ]

    async def _handle(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        path = request.url.path
        if self.down:
            raise httpx.ConnectError("down", request=request)
        if path == "/api/ps":
            entry = self._take(self.ps_seq)
            if entry is None:
                raise httpx.ConnectError("down", request=request)
            return httpx.Response(200, json={"models": entry})
        if path == "/api/version":
            return httpx.Response(200, json={"version": self.version})
        if path == "/api/tags":
            return httpx.Response(
                200, json={"models": [{"name": t, "model": t} for t in self.tags]}
            )
        if path == "/api/chat":
            body = json.loads(request.content)
            json_entry = self._take(self.json_replies) if "format" in body else None
            # A tool_replies entry (a list of ToolCall) answers a streamed tools request; None falls through to
            # replies. warm() also sends tools but is not streamed, so it must not use up an entry.
            tool_entry = (
                self.tool_replies.pop(0)
                if body.get("tools") and self.tool_replies and body.get("stream", True) and "format" not in body
                else None
            )
            stream_entry = (
                self._take(self.replies)
                if tool_entry is None and body.get("stream", True) and "format" not in body and body.get("messages")
                else None
            )
            if self.delay_s:
                await asyncio.sleep(self.delay_s)
            if self.error is not None:
                return httpx.Response(
                    200, content=json.dumps({"error": self.error}).encode() + b"\n"
                )
            if "format" in body:
                return httpx.Response(
                    200,
                    json={
                        "message": {"role": "assistant", "content": json_entry},
                        "done": True,
                    },
                )
            if tool_entry is not None:
                tc = [{"function": {"name": c.name, "arguments": c.arguments}} for c in tool_entry]
                lines = [
                    json.dumps({"message": {"role": "assistant", "content": "", "tool_calls": tc}, "done": False}),
                    json.dumps({"message": {"role": "assistant", "content": ""}, "done": True,
                                "done_reason": "stop", "eval_count": 1, "prompt_eval_count": 10}),
                ]
                return httpx.Response(200, content=("\n".join(lines) + "\n").encode())
            if stream_entry is None:
                return httpx.Response(200, json={"message": {"content": ""}, "done": True})
            lines = [
                json.dumps({"message": {"role": "assistant", "content": s}, "done": False})
                for s in stream_entry
            ]
            lines.append(
                json.dumps(
                    {
                        "message": {"role": "assistant", "content": ""},
                        "done": True,
                        "done_reason": "stop",
                        "eval_count": len(stream_entry),
                        "prompt_eval_count": 10,
                    }
                )
            )
            return httpx.Response(200, content=("\n".join(lines) + "\n").encode())
        return httpx.Response(404)


def make_client(fake: FakeOllama) -> OllamaClient:
    return OllamaClient("http://127.0.0.1:50000", MODEL, transport=fake.transport())


class Recorder:
    def __init__(self) -> None:
        self.calls: list[tuple[str, dict]] = []

    async def __call__(self, method: str, params: dict) -> None:
        self.calls.append((method, params))
