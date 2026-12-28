"""Model gate: chat always wins over background work (import extraction)."""
from __future__ import annotations

import asyncio
import math
import time
from collections.abc import AsyncIterator, Awaitable, Callable
from contextlib import AbstractAsyncContextManager, asynccontextmanager
from typing import TypeVar

T = TypeVar("T")


class ModelGate:
    def __init__(self, monotonic: Callable[[], float] = time.monotonic) -> None:
        self._monotonic = monotonic
        self._active = 0
        self._last_end: float | None = None
        self._idle = asyncio.Event()
        self._idle.set()
        self._bg: set[asyncio.Future] = set()

    @property
    def chat_active(self) -> bool:
        return self._active > 0

    @property
    def background_active(self) -> bool:
        return bool(self._bg)

    def idle_seconds(self) -> float:
        if self._last_end is None:
            return math.inf
        return self._monotonic() - self._last_end

    def chat(self) -> AbstractAsyncContextManager[None]:
        return self._chat()

    @asynccontextmanager
    async def _chat(self) -> AsyncIterator[None]:
        self._active += 1
        self._idle.clear()
        for task in list(self._bg):
            task.cancel()
        try:
            yield
        finally:
            self._active -= 1
            self._last_end = self._monotonic()
            if self._active == 0:
                self._idle.set()

    async def run_background(self, factory: Callable[[], Awaitable[T]]) -> T:
        me = asyncio.current_task()
        while True:
            # A chat can start between the event being set and this task resuming; re-check.
            while self._active:
                await self._idle.wait()
            task = asyncio.ensure_future(factory())
            self._bg.add(task)
            try:
                return await task
            except asyncio.CancelledError:
                if me is not None and me.cancelling():
                    raise
                if not task.cancelled():
                    raise
            finally:
                self._bg.discard(task)
