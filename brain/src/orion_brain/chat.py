"""Chat service: chat.send / chat.cancel with the clock rule, post-filter and one regeneration."""
from __future__ import annotations

import asyncio
import logging
import uuid
from collections.abc import AsyncIterator, Callable
from datetime import datetime
from zoneinfo import ZoneInfo

from .clock import answer_clock
from .gate import ModelGate
from .ollama import Delta, OllamaClient, OllamaError  # ToolCalls are handled by the agent loop (Task 3)
from .persona.stream_filter import SentenceFilter
from .prompt import CORRECTIVE_NOTE, PrefixHolder, build_messages
from .rpc import INVALID_PARAMS, Deferred, Notify, RpcError
from .sessions import SessionStore

log = logging.getLogger("orion_brain.chat")

CHAT_TEMPERATURE = 0.7
CHAT_NUM_PREDICT = 400
MAX_INPUT_CHARS = 20_000
FIRST_TOKEN_TIMEOUT_S = 30.0
MODEL_DOWN_MESSAGE = "My model isn't responding yet. Give it a few seconds and try again."
TOO_LONG_MESSAGE = "That's too long for one message. Keep it under 20,000 characters."
EMPTY_MESSAGE = "Say something first."
GONE_MESSAGE = "That conversation is gone."
FALLBACK_REPLY = "I lost my train of thought there. Try me again?"


class ChatService:
    def __init__(
        self,
        *,
        client: OllamaClient,
        sessions: SessionStore,
        prefix: PrefixHolder,
        gate: ModelGate,
        notify: Notify,
        tz: str,
        now: Callable[[], datetime],
        first_token_timeout: float = FIRST_TOKEN_TIMEOUT_S,
        tools: list[dict] | None = None,
    ) -> None:
        self._tools = tools
        self._client = client
        self._sessions = sessions
        self._prefix = prefix
        self._gate = gate
        self._notify = notify
        self._tz = tz
        self._now = now
        self._first_token_timeout = first_token_timeout
        self._task: asyncio.Task | None = None
        self._rid: str | None = None

    async def send(self, params: dict) -> Deferred:
        text = params["text"]
        if not isinstance(text, str):
            raise RpcError(INVALID_PARAMS, "Invalid params")
        text = text.strip()
        if not text:
            raise RpcError(INVALID_PARAMS, EMPTY_MESSAGE)
        if len(text) > MAX_INPUT_CHARS:
            raise RpcError(INVALID_PARAMS, TOO_LONG_MESSAGE)
        session_id = params.get("session_id")
        if session_id is not None and not isinstance(session_id, str):
            raise RpcError(INVALID_PARAMS, "Invalid params")
        if session_id is not None and not self._sessions.exists(session_id):
            raise RpcError(INVALID_PARAMS, GONE_MESSAGE)
        await self._cancel_running()
        rid = uuid.uuid4().hex
        self._rid = rid

        def start() -> None:
            self._task = asyncio.get_running_loop().create_task(self._run(rid, text, session_id))

        return Deferred({"request_id": rid}, after=start)

    async def cancel(self, params: dict) -> dict:
        rid = params.get("request_id")
        task = self._task
        if task is None or task.done() or rid != self._rid:
            return {"ok": False}
        task.cancel()
        await self._wait(task)
        return {"ok": True}

    async def shutdown(self) -> None:
        """Cancel any running reply and wait for it to end."""
        await self._cancel_running()

    async def wait_idle(self) -> None:
        task = self._task
        if task is not None:
            await self._wait(task)

    @staticmethod
    async def _wait(task: asyncio.Task) -> None:
        await asyncio.wait([task])  # never raises the task's own result or cancellation

    async def _cancel_running(self) -> None:
        task = self._task
        if task is not None and not task.done():
            task.cancel()
            await self._wait(task)

    async def _stream(self, messages: list[dict]) -> AsyncIterator[str]:
        stream = self._client.stream_chat(
            messages, tools=self._tools, temperature=CHAT_TEMPERATURE, num_predict=CHAT_NUM_PREDICT
        ).__aiter__()
        first = True
        try:
            while True:
                try:
                    if first:
                        item = await asyncio.wait_for(stream.__anext__(), self._first_token_timeout)
                    else:
                        item = await stream.__anext__()
                except StopAsyncIteration:
                    return
                except TimeoutError as e:
                    raise OllamaError("first token timeout") from e
                if isinstance(item, Delta):
                    first = False
                    yield item.text
        finally:
            await stream.aclose()

    async def _run(self, rid: str, text: str, session_id: str | None = None) -> None:
        emitted: list[str] = []
        sid: str | None = None
        try:
            local = self._now().astimezone(ZoneInfo(self._tz))
            sid = session_id or self._sessions.current()
            if session_id:
                self._sessions.touch(sid)
            history = self._sessions.history(sid)
            self._sessions.add(sid, "user", text, request_id=rid)
            clock = answer_clock(text, local)
            if clock is not None:
                await self._notify("chat.delta", {"request_id": rid, "text": clock})
                await self._notify("chat.done", {"request_id": rid, "dropped_sentences": 0})
                self._sessions.add(sid, "assistant", clock, request_id=rid, source="clock")
                return
            grounding = "\n".join([self._prefix.card, *(m.content for m in history), text])
            dropped = 0
            async with self._gate.chat():
                for note in (None, CORRECTIVE_NOTE):
                    flt = SentenceFilter(grounding)
                    messages = build_messages(
                        self._prefix.text, history, text, local, self._tz, corrective_note=note
                    )

                    async def emit(sentences: list[str]) -> None:
                        for s in sentences:
                            piece = s if not emitted else " " + s
                            emitted.append(piece)
                            await self._notify("chat.delta", {"request_id": rid, "text": piece})

                    async for delta in self._stream(messages):
                        await emit(flt.feed(delta))
                    await emit(flt.finish())
                    dropped += flt.dropped
                    if emitted:
                        break
            source = "llm"
            if not emitted:
                source = "fallback"
                emitted.append(FALLBACK_REPLY)
                await self._notify("chat.delta", {"request_id": rid, "text": FALLBACK_REPLY})
            await self._notify("chat.done", {"request_id": rid, "dropped_sentences": dropped})
            self._sessions.add(sid, "assistant", "".join(emitted), request_id=rid, source=source, dropped=dropped)
        except OllamaError:
            log.warning("model unavailable for request %s", rid)
            await self._notify("chat.error", {"request_id": rid, "message": MODEL_DOWN_MESSAGE})
        except Exception as e:
            # Any other failure must still end the turn, or the popup streams forever.
            log.error("chat request %s failed: %s", rid, type(e).__name__)
            await self._notify("chat.error", {"request_id": rid, "message": MODEL_DOWN_MESSAGE})
        except asyncio.CancelledError:
            if sid is not None and emitted:
                self._sessions.add(sid, "assistant", "".join(emitted), request_id=rid, source="llm")
            raise
