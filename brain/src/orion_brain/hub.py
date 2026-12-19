"""Holds the one live WebSocket and serializes sends to it."""
from __future__ import annotations

import asyncio
import contextlib
from typing import Any

from fastapi import WebSocket

from .rpc import notification


class Hub:
    def __init__(self) -> None:
        self._ws: WebSocket | None = None
        self._lock = asyncio.Lock()

    async def attach(self, ws: WebSocket) -> None:
        # Swap and close under the lock so no send is in flight on the old socket.
        async with self._lock:
            old, self._ws = self._ws, ws
            if old is not None and old is not ws:
                with contextlib.suppress(Exception):
                    await old.close()

    def detach(self, ws: WebSocket) -> None:
        if self._ws is ws:
            self._ws = None

    async def send_text(self, text: str, *, to: WebSocket | None = None) -> None:
        """Send on the live socket. With `to`, send only if `to` is still the live socket,
        so a response to a replaced connection never lands on its successor."""
        async with self._lock:
            ws = self._ws
            if ws is None or (to is not None and ws is not to):
                return
            with contextlib.suppress(Exception):
                await ws.send_text(text)

    async def notify(self, method: str, params: dict[str, Any]) -> None:
        await self.send_text(notification(method, params))
