import asyncio
import json
import sqlite3
from datetime import UTC, datetime
from types import SimpleNamespace

import pytest

from fakes import FakeOllama, Recorder, make_client
from orion_brain.db import connect
from orion_brain.gate import ModelGate
from orion_brain.importer.job import IMPORT_FAILED, ImportRunner
from orion_brain.memory.facts import FactStore
from orion_brain.rpc import APP_ERROR, INVALID_PARAMS, RpcError
from zipfactory import make_zip

FACT = {"category": "preference", "text": "Takes coffee black", "evidence": "I take my coffee black.",
        "confidence": 0.9, "sensitive": False, "valid_from": None}


@pytest.fixture
def runner(tmp_path):
    def build(fake):
        conn = connect(tmp_path / "o.sqlite")
        imports = tmp_path / "imports"
        imports.mkdir(exist_ok=True)
        now = lambda: datetime(2026, 12, 19, tzinfo=UTC)
        gate, rec = ModelGate(), Recorder()
        r = ImportRunner(conn=conn, client=make_client(fake), facts=FactStore(conn, now), gate=gate,
                         notify=rec, imports_dir=imports, now=now)
        return SimpleNamespace(runner=r, fake=fake, rec=rec, imports=imports, gate=gate)
    return build


@pytest.mark.anyio
async def test_claude_zip_is_stage1_only(runner):
    t = runner(FakeOllama())
    make_zip(t.imports / "e.zip", {"profile.md": b"- [stated] name: Sam\n- [stated] city: Pittsburgh\n"})
    job = (await t.runner.start({"path": str(t.imports / "e.zip"), "kind": "claude_export"}))["job_id"]
    await t.runner.wait_idle()
    assert t.rec.calls == [("import.progress", {"job_id": job, "done": 1, "total": 1}),
                           ("import.done", {"job_id": job, "pending": 2})]
    assert t.fake.chat_bodies() == []


@pytest.mark.anyio
async def test_prose_goes_through_stage2(runner):
    t = runner(FakeOllama(json_replies=[json.dumps({"facts": [FACT]})]))
    (t.imports / "about.md").write_text("I take my coffee black.\n")
    job = (await t.runner.start({"path": str(t.imports / "about.md"), "kind": "about_me"}))["job_id"]
    await t.runner.wait_idle()
    assert t.rec.calls == [("import.progress", {"job_id": job, "done": 1, "total": 2}),
                           ("import.progress", {"job_id": job, "done": 2, "total": 2}),
                           ("import.done", {"job_id": job, "pending": 1})]


@pytest.mark.anyio
async def test_refusals(tmp_path, runner):
    t = runner(FakeOllama(json_replies=[json.dumps({"facts": [FACT]})], delay_s=0.5))
    (tmp_path / "outside.md").write_text("x")
    with pytest.raises(RpcError) as e:
        await t.runner.start({"path": str(tmp_path / "outside.md"), "kind": "about_me"})
    assert e.value.code == INVALID_PARAMS
    (t.imports / "about.md").write_text("I take my coffee black.\n")
    await t.runner.start({"path": str(t.imports / "about.md"), "kind": "about_me"})
    with pytest.raises(RpcError) as e:
        await t.runner.start({"path": str(t.imports / "about.md"), "kind": "about_me"})
    assert e.value.code == APP_ERROR
    await t.runner.wait_idle()


@pytest.mark.anyio
async def test_chat_preempts_extraction(runner):
    t = runner(FakeOllama(json_replies=[json.dumps({"facts": [FACT]})], delay_s=0.3))
    (t.imports / "about.md").write_text("I take my coffee black.\n")
    job = (await t.runner.start({"path": str(t.imports / "about.md"), "kind": "about_me"}))["job_id"]
    await asyncio.sleep(0.1)
    async with t.gate.chat():
        pass
    await t.runner.wait_idle()
    assert t.rec.calls[-1] == ("import.done", {"job_id": job, "pending": 1})
    assert len([b for b in t.fake.chat_bodies() if "format" in b]) == 2


@pytest.mark.anyio
async def test_job_failure_reports_and_unblocks(runner, monkeypatch):
    t = runner(FakeOllama())
    make_zip(t.imports / "e.zip", {"profile.md": b"- [stated] name: Sam\n"})

    def boom(self, facts):
        raise sqlite3.OperationalError("disk I/O error")

    monkeypatch.setattr(FactStore, "add_pending", boom)
    job = (await t.runner.start({"path": str(t.imports / "e.zip"), "kind": "claude_export"}))["job_id"]
    await t.runner.wait_idle()
    assert t.rec.calls[-1] == ("import.error", {"job_id": job, "message": IMPORT_FAILED})
    assert tuple(t.runner.conn.execute("select status, error from import_jobs where id = ?", (job,)).fetchone()) == ("failed", "OperationalError")
    monkeypatch.undo()
    await t.runner.start({"path": str(t.imports / "e.zip"), "kind": "claude_export"})
    await t.runner.wait_idle()
    assert t.rec.calls[-1][0] == "import.done"


def test_stale_running_rows_are_failed(runner):
    t = runner(FakeOllama())
    t.runner.conn.execute("insert into import_jobs (id, path, kind, status, started_at) values ('old', 'x', 'dump', 'running', '2026-12-19T00:00:00.000+00:00')")
    assert t.runner.fail_stale_jobs() == 1
    assert t.runner.conn.execute("select status from import_jobs where id = 'old'").fetchone()[0] == "failed"
