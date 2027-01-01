"""Chat service: chat.send / chat.cancel with the clock rule, post-filter and one regeneration."""
from __future__ import annotations

import asyncio
import logging
import uuid
from collections.abc import Callable
from datetime import datetime
from zoneinfo import ZoneInfo

from .clock import answer_clock
from .dashboard import Dashboard, Last
from .gate import ModelGate
from .agent import CHAT_NUM_PREDICT as CHAT_NUM_PREDICT
from .agent import CHAT_TEMPERATURE as CHAT_TEMPERATURE
from .agent import FALLBACK_REPLY as FALLBACK_REPLY
from .agent import TurnCtx, run_turn
from .ollama import OllamaClient, OllamaError
from .prompt import PrefixHolder
from .rpc import INVALID_PARAMS, Deferred, Notify, RpcError
from .sessions import SessionStore
from .tools.bridge import ActionBridge

log = logging.getLogger("orion_brain.chat")

MAX_INPUT_CHARS = 20_000
FIRST_TOKEN_TIMEOUT_S = 30.0
MODEL_DOWN_MESSAGE = "My model isn't responding yet. Give it a few seconds and try again."
TOO_LONG_MESSAGE = "That's too long for one message. Keep it under 20,000 characters."
EMPTY_MESSAGE = "Say something first."
GONE_MESSAGE = "That conversation is gone."
ORIGINS = ("typed", "push_to_talk", "wake", "scheduled")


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
        bridge: ActionBridge | None = None,
        remember: Callable[[str], bool] | None = None,
        private_terms: Callable[[], frozenset[str]] = frozenset,
        known_terms: Callable[[], frozenset[str]] = frozenset,
        look_up: Callable[[str, str], list[str]] | None = None,
        dashboard: Dashboard | None = None,
    ) -> None:
        self._dashboard = dashboard
        self._asked: dict[str, Last] = {}  # the dashboard's last question, by session, for the next message only
        self._interrupted = False  # the last message was a question to the dashboard, and it was cut off
        self._look_up = look_up
        self._remember = remember
        self._private_terms = private_terms
        self._known_terms = known_terms
        self._bridge = bridge or ActionBridge(notify)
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
        self._found: dict[str, list[str]] = {}  # the last search's files, by session, for the next message only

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
        origin = params.get("origin", "typed")
        if origin not in ORIGINS:
            raise RpcError(INVALID_PARAMS, "Invalid params")
        await self._cancel_running()
        rid = uuid.uuid4().hex
        self._rid = rid

        def start() -> None:
            self._task = asyncio.get_running_loop().create_task(self._run(rid, text, session_id, origin))

        return Deferred({"request_id": rid}, after=start)

    async def cancel(self, params: dict) -> dict:
        rid = params.get("request_id")
        task = self._task
        if task is None or task.done() or rid != self._rid:
            return {"ok": False}
        await self._bridge.cancel_all(rid)
        await self._stop(task)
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
            await self._bridge.cancel_all()
            await self._stop(task)

    async def _stop(self, task: asyncio.Task) -> None:
        self._interrupted = self._dashboard is not None and self._dashboard.asking
        task.cancel()
        await self._wait(task)

    async def _run(self, rid: str, text: str, session_id: str | None = None, origin: str = "typed") -> None:
        emitted: list[str] = []
        sid: str | None = None
        interrupted, self._interrupted = self._interrupted, False
        try:
            local = self._now().astimezone(ZoneInfo(self._tz))
            sid = session_id or self._sessions.current()
            if session_id:
                self._sessions.touch(sid)
            last = self._asked.pop(sid, None)
            history = self._sessions.history(sid)
            self._sessions.add(sid, "user", text, request_id=rid)
            clock = answer_clock(text, local)
            if clock is not None:
                await self._notify("chat.delta", {"request_id": rid, "text": clock, "cloud_ok": True})
                await self._notify("chat.done", {"request_id": rid, "dropped_sentences": 0})
                self._sessions.add(sid, "assistant", clock, request_id=rid, source="clock")
                return
            await run_turn(TurnCtx(
                rid=rid, sid=sid, text=text, origin=origin, history=history, prefix=self._prefix, local=local,
                tz=self._tz, client=self._client, gate=self._gate, sessions=self._sessions, bridge=self._bridge,
                notify=self._notify, tools=self._tools, first_token_timeout=self._first_token_timeout,
                emitted=emitted, remember=self._remember, private_terms=self._private_terms(),
                known_terms=self._known_terms(), found=self._found, look_up=self._look_up,
                dashboard=self._dashboard, last=last, asked=self._asked, interrupted=interrupted))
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
