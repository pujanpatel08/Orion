"""Chat sessions and raw message storage. Idle time is measured on the wall clock."""

from __future__ import annotations

import sqlite3
import uuid
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Literal

from orion_brain.db import iso

IDLE_SECONDS = 900
HISTORY_CHAR_BUDGET = 60_000


@dataclass(frozen=True)
class Msg:
    role: Literal["user", "assistant"]
    content: str


class SessionStore:
    def __init__(self, conn: sqlite3.Connection, now: Callable[[], datetime]) -> None:
        self._conn = conn
        self._now = now

    def current(self) -> str:
        now = self._now()
        row = self._conn.execute(
            "SELECT id, last_activity_at FROM sessions ORDER BY last_activity_at DESC, rowid DESC LIMIT 1"
        ).fetchone()
        if row is not None:
            last = datetime.fromisoformat(row["last_activity_at"])
            if now - last < timedelta(seconds=IDLE_SECONDS):
                return row["id"]
        sid = uuid.uuid4().hex
        stamp = iso(now)
        self._conn.execute(
            "INSERT INTO sessions(id, started_at, last_activity_at) VALUES (?,?,?)", (sid, stamp, stamp)
        )
        return sid

    def add(
        self,
        session_id: str,
        role: str,
        content: str,
        *,
        request_id: str | None = None,
        source: str | None = None,
        dropped: int = 0,
    ) -> None:
        stamp = iso(self._now())
        self._conn.execute(
            "INSERT INTO messages(session_id, role, content, created_at, request_id, source, dropped_sentences) "
            "VALUES (?,?,?,?,?,?,?)",
            (session_id, role, content, stamp, request_id, source, dropped),
        )
        self._conn.execute("UPDATE sessions SET last_activity_at = ? WHERE id = ?", (stamp, session_id))

    def history(self, session_id: str) -> list[Msg]:
        rows = self._conn.execute(
            "SELECT role, content FROM messages WHERE session_id = ? ORDER BY id", (session_id,)
        ).fetchall()
        msgs = [Msg(r["role"], r["content"]) for r in rows]
        total = sum(len(m.content) for m in msgs)
        start = 0
        while total > HISTORY_CHAR_BUDGET and start < len(msgs):
            total -= len(msgs[start].content)
            start += 1
        return msgs[start:]
