"""JSON-RPC 2.0 dispatcher."""
from __future__ import annotations

import json
import logging
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass
from typing import Any

from pydantic import ValidationError

log = logging.getLogger("orion_brain.rpc")

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603
APP_ERROR = -32000

Notify = Callable[[str, dict[str, Any]], Awaitable[None]]


class RpcError(Exception):
    def __init__(self, code: int, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


@dataclass(frozen=True)
class Deferred:
    result: dict[str, Any]
    after: Callable[[], None]


Handler = Callable[[dict[str, Any]], Awaitable["dict[str, Any] | Deferred"]]


def _error(id_: Any, code: int, message: str) -> str:
    return json.dumps({"jsonrpc": "2.0", "id": id_, "error": {"code": code, "message": message}})


def notification(method: str, params: dict) -> str:
    return json.dumps({"jsonrpc": "2.0", "method": method, "params": params})


class Dispatcher:
    def __init__(self, handlers: Mapping[str, Handler]):
        self._handlers = dict(handlers)

    async def handle(self, raw: str) -> tuple[str | None, Callable[[], None] | None]:
        try:
            msg = json.loads(raw)
        except (ValueError, TypeError):
            return _error(None, PARSE_ERROR, "Parse error"), None
        if not isinstance(msg, dict) or msg.get("jsonrpc") != "2.0" or not isinstance(msg.get("method"), str):
            id_ = msg.get("id") if isinstance(msg, dict) else None
            return _error(id_, INVALID_REQUEST, "Invalid request"), None
        is_notification = "id" not in msg
        id_ = msg.get("id")
        method = msg["method"]
        handler = self._handlers.get(method)
        if handler is None:
            return (None, None) if is_notification else (_error(id_, METHOD_NOT_FOUND, "Method not found"), None)
        params = msg.get("params", {})
        if not isinstance(params, dict):
            return (None, None) if is_notification else (_error(id_, INVALID_PARAMS, "Invalid params"), None)
        try:
            out = await handler(params)
        except RpcError as e:
            return (None, None) if is_notification else (_error(id_, e.code, e.message), None)
        except (ValidationError, KeyError, TypeError):
            return (None, None) if is_notification else (_error(id_, INVALID_PARAMS, "Invalid params"), None)
        except Exception:
            log.error("handler failed: %s", method)
            return (None, None) if is_notification else (_error(id_, INTERNAL_ERROR, "Internal error"), None)
        after = None
        if isinstance(out, Deferred):
            after, out = out.after, out.result
        if is_notification:
            return None, after
        return json.dumps({"jsonrpc": "2.0", "id": id_, "result": out}), after
