"""Async client for the app's private Ollama server (loopback, never port 11434)."""

from __future__ import annotations

import json
import re
import time
from collections.abc import AsyncIterator
from dataclasses import dataclass

import httpx

NUM_CTX = 32768
SHARED_PORT = 11434
_URL = re.compile(r"^http://127\.0\.0\.1:(\d+)/?$")


class OllamaError(RuntimeError):
    pass


class OllamaUnavailable(OllamaError):
    pass


@dataclass(frozen=True)
class ChatStats:
    prompt_tokens: int | None
    cached_tokens: int | None
    output_tokens: int | None
    load_ms: float | None
    ttft_ms: float | None
    total_ms: float | None


@dataclass(frozen=True)
class Delta:
    text: str


@dataclass(frozen=True)
class ToolCall:
    name: str
    arguments: dict


@dataclass(frozen=True)
class ToolCalls:
    calls: tuple[ToolCall, ...]


@dataclass(frozen=True)
class Done:
    stats: ChatStats


def split_think_tags(raw: str) -> tuple[str, str, bool]:
    """Separate <think>...</think> that leaked into content. Returns (visible, thinking, seen)."""
    if "</think>" in raw:
        before, _, after = raw.rpartition("</think>")
        return after, before.replace("<think>", ""), True
    head = raw.lstrip()
    if head.startswith("<think>"):
        return "", head[len("<think>"):], True
    if head and "<think>".startswith(head):
        return "", "", True
    return raw, "", False


def parse_tool_calls(raw: object) -> tuple[ToolCall, ...]:
    """Turn message.tool_calls into ToolCalls. Arguments may be a dict or a JSON string; bad ones are flagged."""
    calls: list[ToolCall] = []
    for item in raw if isinstance(raw, list) else []:
        fn = item.get("function") if isinstance(item, dict) else None
        if not isinstance(fn, dict) or not isinstance(fn.get("name"), str):
            continue
        args = fn.get("arguments", {})
        if isinstance(args, str):
            try:
                args = json.loads(args) if args.strip() else {}
            except ValueError:
                args = {"__invalid__": args}
        if not isinstance(args, dict):
            args = {"__invalid__": str(args)}
        calls.append(ToolCall(fn["name"], args))
    return tuple(calls)


def _ms(ns: object) -> float | None:
    return round(ns / 1e6, 1) if isinstance(ns, (int, float)) else None


class OllamaClient:
    def __init__(
        self,
        base_url: str,
        model: str,
        *,
        transport: httpx.AsyncBaseTransport | None = None,
    ) -> None:
        m = _URL.match(base_url)
        if not m or int(m.group(1)) == SHARED_PORT:
            raise ValueError("Ollama URL must be http://127.0.0.1:<private port>, not 11434")
        self.base_url = base_url.rstrip("/")
        self.model = model
        self._http = httpx.AsyncClient(
            base_url=self.base_url,
            timeout=httpx.Timeout(connect=5.0, read=300.0, write=30.0, pool=5.0),
            trust_env=False,
            transport=transport,
        )

    async def aclose(self) -> None:
        await self._http.aclose()

    def _body(self, messages: list[dict], **extra: object) -> dict:
        # Without use_mmap, Ollama copies the whole model into memory whenever the Mac is short of it.
        options = {"num_ctx": NUM_CTX, "use_mmap": True, **extra.pop("options", {})}  # type: ignore[arg-type]
        return {
            "model": self.model,
            "messages": messages,
            "think": False,
            "keep_alive": -1,
            "options": options,
            **extra,
        }

    async def _get(self, path: str, *, raise_unavailable: bool = False) -> dict | None:
        try:
            r = await self._http.get(path)
        except (httpx.ConnectError, httpx.ConnectTimeout) as e:
            if raise_unavailable:
                raise OllamaUnavailable(str(e)) from e
            return None
        except httpx.HTTPError:
            return None
        if r.status_code != 200:
            return None
        try:
            return r.json()
        except ValueError:
            return None

    async def version(self) -> str | None:
        data = await self._get("/api/version")
        return data.get("version") if data else None

    async def has_model(self) -> bool:
        data = await self._get("/api/tags")
        if not data:
            return False
        return any(self.model in (m.get("name"), m.get("model")) for m in data.get("models", []))

    async def resident_bytes(self) -> int | None:
        data = await self._get("/api/ps", raise_unavailable=True)
        if not data:
            return None
        sizes = [
            m.get("size", 0)
            for m in data.get("models", [])
            if self.model in (m.get("name"), m.get("model"))
        ]
        return sum(sizes) if sizes else None

    async def _post(self, body: dict) -> httpx.Response:
        try:
            r = await self._http.post("/api/chat", json=body)
        except (httpx.ConnectError, httpx.ConnectTimeout) as e:
            raise OllamaUnavailable(str(e)) from e
        except httpx.HTTPError as e:
            raise OllamaError(type(e).__name__) from e
        if r.status_code != 200:
            raise OllamaError(f"HTTP {r.status_code}")
        return r

    async def warm(self, messages: list[dict], *, tools: list[dict] | None = None) -> None:
        msgs = [*messages, {"role": "user", "content": "hi"}]
        extra: dict = {"tools": tools} if tools else {}
        await self._post(self._body(msgs, stream=False, options={"num_predict": 1}, **extra))

    async def load(self) -> None:
        """Load the model without a prompt. Same num_ctx as a chat, or Ollama would load it twice."""
        await self._post(self._body([], stream=False))

    async def unload(self) -> None:
        await self._post({"model": self.model, "messages": [], "keep_alive": 0})

    async def chat_json(self, messages: list[dict], schema: dict, *, num_predict: int = 4096) -> str:
        body = self._body(
            messages,
            stream=False,
            format=schema,
            options={"temperature": 0, "num_predict": num_predict},
        )
        r = await self._post(body)
        try:
            data = r.json()
        except ValueError as e:
            raise OllamaError("malformed response") from e
        if data.get("error"):
            raise OllamaError(str(data["error"]))
        return (data.get("message") or {}).get("content", "")

    async def stream_chat(
        self,
        messages: list[dict],
        *,
        tools: list[dict] | None = None,
        temperature: float | None = None,
        seed: int | None = None,
        num_predict: int | None = None,
    ) -> AsyncIterator[Delta | ToolCalls | Done]:
        options: dict = {}
        if temperature is not None:
            options["temperature"] = temperature
        if seed is not None:
            options["seed"] = seed
        if num_predict is not None:
            options["num_predict"] = num_predict
        extra: dict = {"tools": tools} if tools else {}
        body = self._body(messages, stream=True, options=options, **extra)
        t0 = time.perf_counter()
        ttft: float | None = None
        raw = ""
        yielded = 0
        tool_calls: list[ToolCall] = []
        try:
            async with self._http.stream("POST", "/api/chat", json=body) as r:
                if r.status_code != 200:
                    await r.aread()
                    raise OllamaError(f"HTTP {r.status_code}")
                async for line in r.aiter_lines():
                    if not line.strip():
                        continue
                    try:
                        chunk = json.loads(line)
                    except ValueError as e:
                        raise OllamaError("malformed stream chunk") from e
                    if chunk.get("error"):
                        raise OllamaError(str(chunk["error"]))
                    content = (chunk.get("message") or {}).get("content")
                    if content:
                        raw += content
                        visible, _, _ = split_think_tags(raw)
                        new = visible[yielded:]
                        if new:
                            yielded = len(visible)
                            if ttft is None:
                                ttft = round((time.perf_counter() - t0) * 1000, 1)
                            yield Delta(new)
                    tool_calls += parse_tool_calls((chunk.get("message") or {}).get("tool_calls"))
                    if chunk.get("done"):
                        if tool_calls:
                            yield ToolCalls(tuple(tool_calls))
                        yield Done(
                            ChatStats(
                                prompt_tokens=chunk.get("prompt_eval_count"),
                                cached_tokens=chunk.get("prompt_eval_cached_count"),
                                output_tokens=chunk.get("eval_count"),
                                load_ms=_ms(chunk.get("load_duration")),
                                ttft_ms=ttft,
                                total_ms=round((time.perf_counter() - t0) * 1000, 1),
                            )
                        )
                        return
        except (httpx.ConnectError, httpx.ConnectTimeout) as e:
            raise OllamaUnavailable(str(e)) from e
        except httpx.HTTPError as e:
            raise OllamaError(type(e).__name__) from e
        raise OllamaError("stream ended without a done chunk")
