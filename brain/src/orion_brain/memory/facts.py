"""Fact store: pending facts from imports, resolved by the owner."""

from __future__ import annotations

import sqlite3
import uuid
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime

from orion_brain.db import iso
from orion_brain.textnorm import fold

CATEGORIES = ("identity", "work_school", "project", "person", "preference", "routine", "interest", "place",
              "tech_setup", "assistant_instruction", "other")


@dataclass(frozen=True)
class NewFact:
    category: str
    text: str
    evidence: str
    confidence: float
    sensitive: bool
    origin: str
    source_path: str | None
    source_chunk: int | None
    source_sha256: str | None
    evidence_start: int | None
    evidence_end: int | None
    valid_from: str | None
    warning: str | None
    default_keep: bool


class FactError(ValueError):
    pass


class FactStore:
    def __init__(self, conn: sqlite3.Connection, now: Callable[[], datetime]):
        self._conn = conn
        self._now = now

    def add_pending(self, facts: list[NewFact]) -> int:
        at = iso(self._now())
        seen = {r[0] for r in self._conn.execute("SELECT norm_text FROM facts WHERE status IN ('pending','active')")}
        inserted = 0
        self._conn.execute("BEGIN")
        try:
            for f in facts:
                norm = fold(f.text)
                if norm in seen:
                    continue
                seen.add(norm)
                fid = uuid.uuid4().hex
                self._conn.execute(
                    "INSERT INTO facts (id, category, text, norm_text, evidence, confidence, sensitive, status, origin,"
                    " source_path, source_chunk, source_sha256, evidence_start, evidence_end, valid_from, warning,"
                    " default_keep, created_at, updated_at) VALUES (?,?,?,?,?,?,?,'pending',?,?,?,?,?,?,?,?,?,?,?)",
                    (fid, f.category, f.text, norm, f.evidence, f.confidence, int(f.sensitive), f.origin,
                     f.source_path, f.source_chunk, f.source_sha256, f.evidence_start, f.evidence_end,
                     f.valid_from, f.warning, int(f.default_keep), at, at))
                self._conn.execute(
                    "INSERT INTO memory_events (fact_id, at, actor, action, before_text, after_text)"
                    " VALUES (?,?,'import','create',NULL,?)", (fid, at, f.text))
                inserted += 1
            self._conn.execute("COMMIT")
        except BaseException:
            self._conn.execute("ROLLBACK")
            raise
        return inserted

    def pending(self) -> list[dict]:
        rows = self._conn.execute("SELECT * FROM facts WHERE status = 'pending' ORDER BY created_at, id")
        return [{
            "id": r["id"], "category": r["category"], "text": r["text"], "evidence": r["evidence"],
            "confidence": float(r["confidence"]), "sensitive": bool(r["sensitive"]), "warning": r["warning"],
            "default_keep": bool(r["default_keep"]), "origin": r["origin"], "source": r["source_path"],
            "valid_from": r["valid_from"],
        } for r in rows]

    def resolve(self, decisions: list[dict]) -> tuple[int, int]:
        at = iso(self._now())
        kept = dropped = 0
        self._conn.execute("BEGIN")
        try:
            for d in decisions:
                action = d.get("action")
                row = self._conn.execute("SELECT text FROM facts WHERE id = ? AND status = 'pending'",
                                         (d.get("id"),)).fetchone()
                if row is None:
                    raise FactError("unknown or non-pending fact")
                before = row["text"]
                if action == "keep":
                    self._conn.execute("UPDATE facts SET status='active', updated_at=? WHERE id=?", (at, d["id"]))
                    after = before
                    kept += 1
                elif action == "edit":
                    text = (d.get("text") or "").strip()
                    if not text:
                        raise FactError("edit needs text")
                    self._conn.execute(
                        "UPDATE facts SET status='active', user_edited=1, text=?, norm_text=?, updated_at=? WHERE id=?",
                        (text, fold(text), at, d["id"]))
                    after = text
                    kept += 1
                elif action == "drop":
                    self._conn.execute("UPDATE facts SET status='dropped', updated_at=? WHERE id=?", (at, d["id"]))
                    after = None
                    dropped += 1
                else:
                    raise FactError("unknown action")
                self._conn.execute(
                    "INSERT INTO memory_events (fact_id, at, actor, action, before_text, after_text)"
                    " VALUES (?,?,'owner',?,?,?)", (d["id"], at, action, before, after))
            self._conn.execute("COMMIT")
        except BaseException:
            self._conn.execute("ROLLBACK")
            raise
        return kept, dropped

    def remember(self, text: str) -> bool:
        """The owner said "remember that ...": active at once. False when it was already known."""
        norm, at, fid = fold(text), iso(self._now()), uuid.uuid4().hex
        if self._conn.execute("SELECT 1 FROM facts WHERE norm_text = ? AND status = 'active'", (norm,)).fetchone():
            return False
        self._conn.execute("BEGIN")
        try:
            self._conn.execute(
                "INSERT INTO facts (id, category, text, norm_text, evidence, confidence, status, origin, created_at, updated_at)"
                " VALUES (?,'other',?,?,?,1.0,'active','owner',?,?)", (fid, text, norm, text, at, at))
            self._conn.execute("INSERT INTO memory_events (fact_id, at, actor, action, before_text, after_text)"
                               " VALUES (?,?,'owner','create',NULL,?)", (fid, at, text))
            self._conn.execute("COMMIT")
        except BaseException:
            self._conn.execute("ROLLBACK")
            raise
        return True

    def active(self) -> list[sqlite3.Row]:
        return self._conn.execute("SELECT * FROM facts WHERE status = 'active' ORDER BY created_at, id").fetchall()
