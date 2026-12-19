"""Memory watchdog: polls the private Ollama, reports status, re-warms and reloads the model."""
from __future__ import annotations

import asyncio
import logging

from . import __version__
from .gate import ModelGate
from .ollama import OllamaClient, OllamaError, OllamaUnavailable
from .prompt import PrefixHolder
from .rpc import Notify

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
        self._prev_failed = False
        self._high_polls = 0

    def status(self) -> dict:
        return {**self._state, "brain_version": __version__}

    def set_loading(self) -> None:
        self._state = {"ollama": "loading", "resident_gb": 0.0}

    async def _warm(self) -> None:
        await self._client.warm([{"role": "system", "content": self._prefix.text}])

    async def _reload(self) -> None:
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
        was_failed, self._prev_failed = self._prev_failed, failed
        if new != self._state:
            self._state = new
            await self._notify("status.changed", dict(new))
        if failed:
            self._high_polls = 0
        elif resident is None:
            self._high_polls = 0
            if was_failed:
                await self._background(self._warm)
        elif resident > RELOAD_ABOVE_BYTES:
            self._high_polls += 1
            if (
                self._high_polls >= RELOAD_AFTER_POLLS
                and not self._gate.chat_active
                and self._gate.idle_seconds() >= RELOAD_IDLE_SECONDS
            ):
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
