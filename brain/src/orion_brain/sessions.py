"""Chat sessions and raw message storage. Idle time is measured on the wall clock."""

from __future__ import annotations

import re
import sqlite3
import uuid
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Literal

from orion_brain.db import iso

IDLE_SECONDS = 900
HISTORY_CHAR_BUDGET = 60_000
TITLE_CHARS = 60
_ON_IT = re.compile(r"^(?:On it\. )+")


@dataclass(frozen=True)
class Msg:
    role: Literal["user", "assistant"]
    content: str


@dataclass(frozen=True)
class SessionInfo:
    id: str
    started_at: str
    last_activity_at: str
    title: str


@dataclass(frozen=True)
class StoredMsg:
    role: str
    content: str
    created_at: str


class SessionStore:
    def __init__(self, conn: sqlite3.Connection, now: Callable[[], datetime]) -> None:
        self._conn = conn
        self._now = now

    def taint(self, session_id: str) -> None:
        self._conn.execute("INSERT OR IGNORE INTO tainted_sessions(session_id) VALUES (?)", (session_id,))

    def is_tainted(self, session_id: str) -> bool:
        row = self._conn.execute(
            "SELECT 1 FROM tainted_sessions WHERE session_id = ?", (session_id,)
        ).fetchone()
        return row is not None

    def mark_private(self, session_id: str) -> None:
        """Something about the owner was said or read here: the model's replies stay off online voices."""
        self._conn.execute("INSERT OR IGNORE INTO private_sessions(session_id) VALUES (?)", (session_id,))

    def is_private(self, session_id: str) -> bool:
        return self._conn.execute("SELECT 1 FROM private_sessions WHERE session_id = ?", (session_id,)).fetchone() is not None

    def current(self) -> str:
        now = self._now()
        row = self._conn.execute(
            "SELECT id, last_activity_at FROM sessions ORDER BY last_activity_at DESC, rowid DESC LIMIT 1"
        ).fetchone()
        if row is not None:
            last = datetime.fromisoformat(row["last_activity_at"])
            if now - last < timedelta(seconds=IDLE_SECONDS):
                return row["id"]
        return self.new()

    def new(self) -> str:
        sid = uuid.uuid4().hex
        stamp = iso(self._now())
        self._conn.execute(
            "INSERT INTO sessions(id, started_at, last_activity_at) VALUES (?,?,?)", (sid, stamp, stamp)
        )
        return sid

    def exists(self, session_id: str) -> bool:
        row = self._conn.execute("SELECT 1 FROM sessions WHERE id = ?", (session_id,)).fetchone()
        return row is not None

    def touch(self, session_id: str) -> None:
        self._conn.execute(
            "UPDATE sessions SET last_activity_at = ? WHERE id = ?", (iso(self._now()), session_id)
        )

    def list(self, limit: int) -> list[SessionInfo]:
        rows = self._conn.execute(
            "SELECT s.id, s.started_at, s.last_activity_at, "
            "(SELECT content FROM messages m WHERE m.session_id = s.id AND m.role = 'user' "
            " ORDER BY m.id LIMIT 1) AS first_user "
            "FROM sessions s WHERE first_user IS NOT NULL "
            "ORDER BY s.last_activity_at DESC, s.rowid DESC LIMIT ?",
            (limit,),
        ).fetchall()
        return [
            SessionInfo(r["id"], r["started_at"], r["last_activity_at"], r["first_user"].strip()[:TITLE_CHARS])
            for r in rows
        ]

    def get(self, session_id: str) -> list[StoredMsg] | None:
        if not self.exists(session_id):
            return None
        rows = self._conn.execute(
            "SELECT role, content, created_at FROM messages WHERE session_id = ? "
            "AND NOT (role = 'assistant' AND content LIKE '[action] %') ORDER BY id", (session_id,)
        ).fetchall()
        return [StoredMsg(r["role"], r["content"], r["created_at"]) for r in rows]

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
        if role == "action":
            # stored as an assistant line (the table allows two roles and three sources, and installed
            # databases keep that schema); get() hides lines starting "[action] " from the chat window
            role, source = "assistant", "llm"
        stamp = iso(self._now())
        self._conn.execute(
            "INSERT INTO messages(session_id, role, content, created_at, request_id, source, dropped_sentences) "
            "VALUES (?,?,?,?,?,?,?)",
            (session_id, role, content, stamp, request_id, source, dropped),
        )
        self._conn.execute("UPDATE sessions SET last_activity_at = ? WHERE id = ?", (stamp, session_id))

    def history(self, session_id: str) -> list[Msg]:
        rows = self._conn.execute(
            "SELECT role, content FROM messages WHERE session_id = ? "
            "AND NOT (role = 'assistant' AND content LIKE '[action] %') ORDER BY id", (session_id,)
        ).fetchall()
        # The app says "On it." itself while a tool runs; left in, the model copies it into its own replies.
        msgs = [Msg(r["role"], _ON_IT.sub("", r["content"]) if r["role"] == "assistant" else r["content"]) for r in rows]
        total = sum(len(m.content) for m in msgs)
        start = 0
        while total > HISTORY_CHAR_BUDGET and start < len(msgs):
            total -= len(msgs[start].content)
            start += 1
        return msgs[start:]
