"""SQLite storage: schema v1 (sessions, messages, facts, memory events, import jobs)."""

from __future__ import annotations

import os
import sqlite3
from datetime import datetime, timezone
from pathlib import Path

SCHEMA_VERSION = 3

_SCHEMA_V1 = """
CREATE TABLE sessions (id TEXT PRIMARY KEY, started_at TEXT NOT NULL, last_activity_at TEXT NOT NULL);
CREATE TABLE messages (
  id INTEGER PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id),
  role TEXT NOT NULL CHECK (role IN ('user','assistant')), content TEXT NOT NULL, created_at TEXT NOT NULL,
  request_id TEXT, source TEXT CHECK (source IN ('llm','clock','fallback')),
  dropped_sentences INTEGER NOT NULL DEFAULT 0);
CREATE INDEX messages_session ON messages(session_id, id);
CREATE TABLE facts (
  id TEXT PRIMARY KEY,
  category TEXT NOT NULL CHECK (category IN ('identity','work_school','project','person','preference','routine','interest','place','tech_setup','assistant_instruction','other')),
  text TEXT NOT NULL, norm_text TEXT NOT NULL, evidence TEXT NOT NULL,
  confidence REAL NOT NULL CHECK (confidence BETWEEN 0 AND 1), sensitive INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL CHECK (status IN ('pending','active','dropped','superseded','archived')),
  origin TEXT NOT NULL, source_path TEXT, source_chunk INTEGER, source_sha256 TEXT,
  evidence_start INTEGER, evidence_end INTEGER, valid_from TEXT, valid_to TEXT,
  pinned INTEGER NOT NULL DEFAULT 0, user_edited INTEGER NOT NULL DEFAULT 0,
  superseded_by TEXT REFERENCES facts(id), session_id TEXT REFERENCES sessions(id),
  warning TEXT, default_keep INTEGER NOT NULL DEFAULT 1,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE INDEX facts_status ON facts(status);
CREATE INDEX facts_norm ON facts(norm_text);
CREATE TABLE memory_events (
  id INTEGER PRIMARY KEY, fact_id TEXT NOT NULL REFERENCES facts(id), at TEXT NOT NULL,
  actor TEXT NOT NULL CHECK (actor IN ('import','owner','system')),
  action TEXT NOT NULL CHECK (action IN ('create','keep','edit','drop')),
  before_text TEXT, after_text TEXT);
CREATE TABLE import_jobs (
  id TEXT PRIMARY KEY, path TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('claude_export','about_me','dump')),
  status TEXT NOT NULL CHECK (status IN ('running','done','failed')),
  done INTEGER NOT NULL DEFAULT 0, total INTEGER NOT NULL DEFAULT 0, pending INTEGER NOT NULL DEFAULT 0,
  error TEXT, started_at TEXT NOT NULL, finished_at TEXT);
"""


# v2: which sessions read text someone else wrote. Sessions that already had messages when this
# migration ran count as tainted (fail closed: the old in-memory flag was lost on restart).
_MIGRATION_V2 = """
CREATE TABLE IF NOT EXISTS tainted_sessions (session_id TEXT PRIMARY KEY REFERENCES sessions(id));
INSERT OR IGNORE INTO tainted_sessions SELECT DISTINCT session_id FROM messages;
"""

# v3: unused since build 105, kept because installed databases have it. Conversations no online voice may read from. Older ones all count as private: nobody checked them.
_MIGRATION_V3 = """
CREATE TABLE IF NOT EXISTS private_sessions (session_id TEXT PRIMARY KEY REFERENCES sessions(id));
INSERT OR IGNORE INTO private_sessions SELECT DISTINCT session_id FROM messages;
"""


def iso(dt: datetime) -> str:
    """UTC ISO-8601 with millisecond precision."""
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).isoformat(timespec="milliseconds")


def connect(path: Path) -> sqlite3.Connection:
    path = Path(path)
    if not path.exists():
        fd = os.open(path, os.O_CREAT | os.O_WRONLY, 0o600)
        os.close(fd)
    os.chmod(path, 0o600)
    conn = sqlite3.connect(path, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode = WAL")
    conn.execute("PRAGMA foreign_keys = ON")
    version = conn.execute("PRAGMA user_version").fetchone()[0]
    if version < SCHEMA_VERSION:
        conn.execute("BEGIN")
        try:
            if version == 0:
                for stmt in _SCHEMA_V1.split(";\n"):
                    if stmt.strip():
                        conn.execute(stmt)
            for script in (*((_MIGRATION_V2,) if version < 2 else ()), _MIGRATION_V3):
                for stmt in script.split(";\n"):
                    if stmt.strip():
                        conn.execute(stmt)
            conn.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
            conn.execute("COMMIT")
        except BaseException:
            conn.execute("ROLLBACK")
            raise
    return conn
