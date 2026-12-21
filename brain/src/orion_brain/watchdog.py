"""Memory watchdog: polls the private Ollama, reports status, re-warms and reloads the model."""
from __future__ import annotations

import asyncio
import logging

from . import __version__
from .gate import ModelGate
from .ollama import OllamaClient, OllamaError, OllamaUnavailable
from .prompt import PrefixHolder
from .rpc import Notify
from .tools.registry import ollama_tools

log = logging.getLogger("orion_brain.watchdog")

POLL_SECONDS = 10.0
RELOAD_ABOVE_BYTES = 10_000_000_000
RELOAD_AFTER_POLLS = 3
RELOAD_IDLE_SECONDS = 120.0


class Watchdog:
    def __init__(self, *, client: OllamaClient, notify: Notify, gate: ModelGate, prefix: PrefixHolder) -> None:
        self._client = client
        self._notify = notify
        self._gate = gate
        self._prefix = prefix
        self._state: dict = {"ollama": "down", "resident_gb": 0.0}
        # Outcome of the last real poll ("down" / "loading" / "ready"); None before the first one.
        self._last_poll: str | None = None
        self._high_polls = 0

    def status(self) -> dict:
        return {**self._state, "brain_version": __version__}

    def set_loading(self) -> None:
        self._state = {"ollama": "loading", "resident_gb": 0.0}

    async def _warm(self) -> None:
        await self._client.warm([{"role": "system", "content": self._prefix.text}], tools=ollama_tools())

    def _reload_allowed(self) -> bool:
        return not self._gate.chat_active and self._gate.idle_seconds() >= RELOAD_IDLE_SECONDS

    async def _reload(self) -> None:
        # The gate re-runs this after a chat preempts it; never unload a model the owner just used.
        if not self._reload_allowed():
            return
        await self._client.unload()
        await self._warm()

    async def _background(self, factory) -> None:
        try:
            await self._gate.run_background(factory)
        except OllamaError:
            log.warning("watchdog background model work failed")

    async def poll_once(self) -> dict:
        failed = False
        resident: int | None = None
        try:
            resident = await self._client.resident_bytes()
            if resident is None:
                new = {"ollama": "loading", "resident_gb": 0.0}
            else:
                new = {"ollama": "ready", "resident_gb": round(resident / 1e9, 2)}
        except OllamaUnavailable:
            failed = True
            new = {"ollama": "down", "resident_gb": 0.0}
        last, self._last_poll = self._last_poll, new["ollama"]
        if new != self._state:
            self._state = new
            await self._notify("status.changed", dict(new))
        if failed:
            self._high_polls = 0
        elif resident is None:
            self._high_polls = 0
            # Re-warm once when the model goes missing: after a failed poll, or straight from
            # ready when the private server restarted between two polls (a restart takes ~1.5 s,
            # so most restarts never show up as a failed poll).
            if last in ("down", "ready"):
                await self._background(self._warm)
        elif resident > RELOAD_ABOVE_BYTES:
            self._high_polls += 1
            if self._high_polls >= RELOAD_AFTER_POLLS and self._reload_allowed():
                self._high_polls = 0
                await self._background(self._reload)
        else:
            self._high_polls = 0
        return dict(new)

    async def run(self) -> None:
        while True:
            try:
                await self.poll_once()
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("watchdog poll failed")
            await asyncio.sleep(POLL_SECONDS)
