"""The brain asks, the app acts: action.run out, action.result back."""
from __future__ import annotations

import asyncio
import uuid
from dataclasses import dataclass

from ..rpc import Notify
from .policy import Decision
from .registry import Tier

TIMEOUT_S = 90.0


@dataclass
class _Open:
    request_id: str
    future: asyncio.Future


class ActionBridge:
    def __init__(self, notify: Notify, timeout_s: float = TIMEOUT_S) -> None:
        self._notify = notify
        self._timeout = timeout_s
        self._open: dict[str, _Open] = {}

    async def run(self, request_id: str, tool: str, args: dict, decision: Decision, summary: str,
                  *, tainted: bool = False) -> dict:
        call_id = uuid.uuid4().hex
        fut: asyncio.Future = asyncio.get_running_loop().create_future()
        self._open[call_id] = _Open(request_id, fut)
        await self._notify("action.run", {
            "call_id": call_id, "request_id": request_id, "tool": tool, "args": args,
            "tier": "confirm" if decision.tier >= Tier.CONFIRM else "auto",
            "reason": decision.reason, "summary": summary,
            "tainted": tainted or decision.reason == "tainted",
        })
        try:
            return await asyncio.wait_for(asyncio.shield(fut), self._timeout)
        except TimeoutError:
            await self._drop(call_id)
            return {"ok": False, "error": "timed out"}
        except asyncio.CancelledError:
            await self._drop(call_id)
            raise
        finally:
            self._open.pop(call_id, None)

    async def _drop(self, call_id: str) -> None:
        entry = self._open.pop(call_id, None)
        if entry is not None:
            if not entry.future.done():
                entry.future.cancel()
            await self._notify("action.cancel", {"call_id": call_id})

    async def result(self, params: dict) -> dict:
        call_id = params.get("call_id")
        entry = self._open.get(call_id) if isinstance(call_id, str) else None
        if entry is None or entry.future.done():
            return {"ok": False}
        out = {"ok": bool(params.get("ok"))}
        for key in ("result", "error", "undo_id"):
            if params.get(key) is not None:
                out[key] = params[key]
        entry.future.set_result(out)
        return {"ok": True}

    async def cancel_all(self, request_id: str | None = None) -> None:
        for call_id, entry in list(self._open.items()):
            if request_id is not None and entry.request_id != request_id:
                continue
            self._open.pop(call_id, None)
            await self._notify("action.cancel", {"call_id": call_id})
            if not entry.future.done():
                entry.future.set_result({"ok": False, "error": "cancelled"})
