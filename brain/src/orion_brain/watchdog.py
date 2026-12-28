"""Memory watchdog: polls the private Ollama, reports status, re-warms and reloads the model,
and frees its memory (about 6 GB) while nobody is using Orion."""
from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import Callable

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
UNLOAD_IDLE_SECONDS = 600.0


class Watchdog:
    def __init__(self, *, client: OllamaClient, notify: Notify, gate: ModelGate, prefix: PrefixHolder,
                 monotonic: Callable[[], float] = time.monotonic) -> None:
        self._client = client
        self._notify = notify
        self._gate = gate
        self._prefix = prefix
        self._state: dict = {"ollama": "down", "resident_gb": 0.0}
        # Outcome of the last real poll ("down" / "loading" / "ready"); None before the first one.
        self._last_poll: str | None = None
        self._high_polls = 0
        self._monotonic = monotonic
        self._wanted_at = monotonic()  # the last time the owner opened Orion, or the start
        self._asleep = False           # unloaded on purpose, so a missing model is not a fault
        self._waking: asyncio.Task | None = None

    @property
    def asleep(self) -> bool:
        return self._asleep

    def status(self) -> dict:
        return {**self._state, "brain_version": __version__}

    def set_loading(self) -> None:
        self._state = {"ollama": "loading", "resident_gb": 0.0}

    async def _warm(self) -> None:
        await self._client.warm([{"role": "system", "content": self._prefix.text}], tools=ollama_tools())

    async def wake(self) -> None:
        """The owner opened Orion: start loading now, so the model is ready by the time they finish asking."""
        self._wanted_at = self._monotonic()
        if not self._asleep or (self._waking is not None and not self._waking.done()):
            return
        self._waking = asyncio.get_running_loop().create_task(self._wake())

    async def _wake(self) -> None:
        self._asleep = False
        await self._set({"ollama": "loading", "resident_gb": 0.0})
        try:
            # Outside the gate: a question asked meanwhile must join this load, not cancel it.
            await self._client.load()
        except OllamaError:
            log.warning("could not load the model")
            return
        await self._background(self._warm)

    async def shutdown(self) -> None:
        if self._waking is not None and not self._waking.done():
            self._waking.cancel()
            await asyncio.wait([self._waking])

    async def _set(self, new: dict) -> None:
        if new != self._state:
            self._state = new
            await self._notify("status.changed", dict(new))

    def _unused(self) -> bool:
        idle = min(self._gate.idle_seconds(), self._monotonic() - self._wanted_at)
        waking = self._waking is not None and not self._waking.done()
        return idle >= UNLOAD_IDLE_SECONDS and not (waking or self._gate.chat_active or self._gate.background_active)

    async def _sleep(self) -> None:
        idle = min(self._gate.idle_seconds(), self._monotonic() - self._wanted_at)
        if self._gate.chat_active or idle < UNLOAD_IDLE_SECONDS:
            return  # the owner came back while this waited
        await self._client.unload()
        self._asleep = True
        log.info("model unloaded after %d idle seconds", UNLOAD_IDLE_SECONDS)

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
                new = {"ollama": "asleep" if self._asleep else "loading", "resident_gb": 0.0}
            else:
                self._asleep = False
                new = {"ollama": "ready", "resident_gb": round(resident / 1e9, 2)}
        except OllamaUnavailable:
            failed = True
            new = {"ollama": "down", "resident_gb": 0.0}
        last, self._last_poll = self._last_poll, new["ollama"]
        await self._set(new)
        if failed:
            self._high_polls = 0
        elif resident is None:
            self._high_polls = 0
            # Re-warm once when the model goes missing: after a failed poll, or straight from
            # ready when the private server restarted between two polls (a restart takes ~1.5 s,
            # so most restarts never show up as a failed poll).
            if last in ("down", "ready") and not self._asleep:
                await self._background(self._warm)
        elif self._unused():
            self._high_polls = 0
            await self._background(self._sleep)
            if self._asleep:
                self._last_poll = "asleep"
                await self._set({"ollama": "asleep", "resident_gb": 0.0})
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
