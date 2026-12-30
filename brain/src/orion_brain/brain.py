"""Composition root: builds every service and the JSON-RPC handler map."""
from __future__ import annotations

import asyncio
import logging
from dataclasses import asdict
from datetime import datetime, timezone
from typing import Any, Literal

import httpx
from pydantic import BaseModel, Field, ValidationError

from .chat import GONE_MESSAGE, ChatService
from .dashboard import Dashboard
from .db import connect
from .gate import ModelGate
from .handshake import Handshake
from .hub import Hub
from .importer.job import ImportRunner
from .memory.facts import FactError, FactStore
from .memory.lookup import find_facts
from .memory.profile import build_profile_card, choose_facts
from .ollama import OllamaClient, OllamaError
from .privacy import private_terms
from .prompt import PrefixHolder
from .rpc import INVALID_PARAMS, Dispatcher, RpcError
from .sessions import SessionStore
from .tokens import estimate_tokens
from .tools.bridge import ActionBridge
from .tools.registry import ollama_tools
from .watchdog import Watchdog

log = logging.getLogger("orion_brain.brain")


class _Decision(BaseModel):
    id: str
    action: Literal["keep", "edit", "drop"]
    text: str | None = None


class _Resolve(BaseModel):
    decisions: list[_Decision]


class _ListParams(BaseModel):
    limit: int = Field(50, ge=1, le=200)


class _GetParams(BaseModel):
    id: str


def _now() -> datetime:
    return datetime.now(timezone.utc)


class Brain:
    def __init__(self, hs: Handshake, *, transport: httpx.AsyncBaseTransport | None = None, dashboard: Dashboard | None = None) -> None:
        self.hs = hs
        self.hub = Hub()
        self.conn = connect(hs.data_dir / "orion.sqlite")
        imports = hs.data_dir / "imports"
        imports.mkdir(mode=0o700, exist_ok=True)
        self.client = OllamaClient(hs.ollama_url, hs.model, transport=transport)
        self.gate = ModelGate()
        self.facts = FactStore(self.conn, _now)
        self.sessions = SessionStore(self.conn, _now)
        self.prefix = PrefixHolder()
        self.watchdog = Watchdog(client=self.client, notify=self.hub.notify, gate=self.gate, prefix=self.prefix)
        self.bridge = ActionBridge(self.hub.notify)
        self.chat = ChatService(client=self.client, sessions=self.sessions, prefix=self.prefix, gate=self.gate,
                                notify=self.hub.notify, tz=hs.tz, now=_now, tools=ollama_tools(),
                                bridge=self.bridge, remember=self._remember,
                                private_terms=lambda: private_terms(self.facts.active()),
                                known_terms=lambda: private_terms(self.facts.active(), None),
                                look_up=self._look_up, dashboard=dashboard)
        self.importer = ImportRunner(conn=self.conn, client=self.client, facts=self.facts, gate=self.gate,
                                     notify=self.hub.notify, imports_dir=imports, now=_now)
        self.dispatcher = Dispatcher({
            "chat.send": self.chat.send,
            "chat.cancel": self.chat.cancel,
            "action.result": self.bridge.result,
            "chat.sessions.list": self._sessions_list,
            "chat.session.get": self._session_get,
            "chat.session.new": self._session_new,
            "status.get": self._status,
            "model.wake": self._model_wake,
            "import.start": self.importer.start,
            "memory.pending.list": self._pending_list,
            "memory.pending.resolve": self._pending_resolve,
        })
        self._tasks: set[asyncio.Task] = set()
        self._startup_task: asyncio.Task | None = None
        self.refresh_prefix(warm=False)

    # --- handlers -------------------------------------------------------------------------------

    async def _status(self, params: dict[str, Any]) -> dict[str, Any]:
        return self.watchdog.status()

    async def _model_wake(self, params: dict[str, Any]) -> dict[str, Any]:
        await self.watchdog.wake()
        return {"ok": True}

    async def _sessions_list(self, params: dict[str, Any]) -> dict[str, Any]:
        try:
            req = _ListParams.model_validate(params)
        except ValidationError as e:
            raise RpcError(INVALID_PARAMS, "Invalid params") from e
        return {"sessions": [asdict(s) for s in self.sessions.list(req.limit)]}

    async def _session_get(self, params: dict[str, Any]) -> dict[str, Any]:
        try:
            req = _GetParams.model_validate(params)
        except ValidationError as e:
            raise RpcError(INVALID_PARAMS, "Invalid params") from e
        msgs = self.sessions.get(req.id)
        if msgs is None:
            raise RpcError(INVALID_PARAMS, GONE_MESSAGE)
        return {"id": req.id, "messages": [asdict(m) for m in msgs]}

    async def _session_new(self, params: dict[str, Any]) -> dict[str, Any]:
        return {"id": self.sessions.new()}

    async def _pending_list(self, params: dict[str, Any]) -> dict[str, Any]:
        return {"facts": self.facts.pending()}

    async def _pending_resolve(self, params: dict[str, Any]) -> dict[str, Any]:
        try:
            req = _Resolve.model_validate(params)
        except ValidationError as e:
            raise RpcError(INVALID_PARAMS, "Invalid params") from e
        try:
            kept, dropped = self.facts.resolve([d.model_dump(exclude_none=True) for d in req.decisions])
        except FactError as e:
            raise RpcError(INVALID_PARAMS, "Invalid params") from e
        self.refresh_prefix()
        return {"kept": kept, "dropped": dropped}

    def _remember(self, text: str) -> bool:
        new = self.facts.remember(text)
        if new:
            self.refresh_prefix()
        return new

    def _look_up(self, question: str, before: str) -> list[str]:
        found = find_facts(question, self._off_card, before=before)
        log.info("looked up %d of %d facts left off the card", len(found), len(self._off_card))
        return found

    # --- prefix and warm-up ---------------------------------------------------------------------

    def refresh_prefix(self, *, warm: bool = True) -> None:
        active = self.facts.active()
        card = build_profile_card(active)
        changed = self.prefix.set_card(card)
        on_card = {f["id"] for f in choose_facts(active)}
        self._off_card = [f for f in active if f["id"] not in on_card]
        log.info("profile card rebuilt: %d facts, %d left out, %d tokens", len(active), len(self._off_card), estimate_tokens(card))
        if changed and warm and not self.watchdog.asleep:
            self._spawn(self._warm())

    def _spawn(self, coro) -> None:
        task = asyncio.get_running_loop().create_task(coro)
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    async def _warm(self) -> None:
        try:
            await self.gate.run_background(lambda: self.client.warm([{"role": "system", "content": self.prefix.text}], tools=ollama_tools()))
        except OllamaError:
            log.warning("warm-up failed")

    async def _startup_tail(self, reachable: bool) -> None:
        try:
            if reachable:
                self.watchdog.set_loading()
                await self._warm()
                await self.watchdog.poll_once()
            await self.watchdog.run()
        except asyncio.CancelledError:
            raise
        except Exception:
            log.exception("startup task failed")

    async def startup(self) -> None:
        self.importer.fail_stale_jobs()
        first = await self.watchdog.poll_once()
        self._startup_task = asyncio.get_running_loop().create_task(self._startup_tail(first["ollama"] != "down"))

    async def shutdown(self) -> None:
        # Cancel, never wait: a reply mid-stream could otherwise hold shutdown for the 300 s read timeout.
        tasks = [t for t in (self._startup_task, *self._tasks) if t is not None]
        for t in tasks:
            t.cancel()
        if tasks:
            await asyncio.wait(tasks)
        await self.watchdog.shutdown()
        await self.chat.shutdown()
        await self.importer.shutdown()
        await self.client.aclose()
        self.conn.close()
