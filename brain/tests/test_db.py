import sqlite3

import pytest

from orion_brain.db import connect


def test_connect_creates_schema_v1(tmp_path):
    c = connect(tmp_path / "orion.sqlite")
    names = {r[0] for r in c.execute("select name from sqlite_master where type='table'")}
    assert {"sessions", "messages", "facts", "memory_events", "import_jobs"} <= names
    assert c.execute("pragma user_version").fetchone()[0] == 2
    assert c.execute("pragma journal_mode").fetchone()[0] == "wal"
    assert c.execute("pragma foreign_keys").fetchone()[0] == 1


def test_reconnect_is_idempotent(tmp_path):
    connect(tmp_path / "o.sqlite").close()
    assert connect(tmp_path / "o.sqlite").execute("pragma user_version").fetchone()[0] == 2


def test_database_file_is_private(tmp_path):
    connect(tmp_path / "o.sqlite")
    assert (tmp_path / "o.sqlite").stat().st_mode & 0o777 == 0o600


def test_fact_status_is_checked(tmp_path):
    c = connect(tmp_path / "o.sqlite")
    with pytest.raises(sqlite3.IntegrityError):
        c.execute(
            "insert into facts(id,category,text,norm_text,evidence,confidence,status,origin,created_at,updated_at) "
            "values('a','other','t','t','e',0.5,'bogus','x','n','n')"
        )


def test_v1_database_migrates_and_old_sessions_count_as_tainted(tmp_path):
    from orion_brain.db import _SCHEMA_V1

    path = tmp_path / "old.sqlite"
    raw = sqlite3.connect(path, isolation_level=None)
    for stmt in _SCHEMA_V1.split(";\n"):
        if stmt.strip():
            raw.execute(stmt)
    raw.execute("insert into sessions values ('a','t','t'), ('b','t','t')")
    raw.execute("insert into messages(session_id, role, content, created_at) values ('a','user','hi','t')")
    raw.execute("pragma user_version = 1")
    raw.close()
    c = connect(path)
    assert c.execute("pragma user_version").fetchone()[0] == 2
    rows = {r[0] for r in c.execute("select session_id from tainted_sessions")}
    assert rows == {"a"}
