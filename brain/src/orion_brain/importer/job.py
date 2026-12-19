"""Import job: stage 1, then stage 2 over leftover prose, in the background."""
from __future__ import annotations

import asyncio
import logging
import sqlite3
import uuid
from collections.abc import Callable
from datetime import datetime
from pathlib import Path
from typing import Literal

from pydantic import BaseModel, ValidationError

from orion_brain.db import iso
from orion_brain.gate import ModelGate
from orion_brain.memory.facts import FactStore
from orion_brain.ollama import OllamaClient, OllamaError
from orion_brain.rpc import APP_ERROR, INVALID_PARAMS, Notify, RpcError

from .checks import vet
from .sources import ImportRejected, SourceItem, check_import_path, read_items
from .stage1 import parse_claude_lines
from .stage2 import chunk_prose, extract

log = logging.getLogger("orion_brain.import")

IMPORT_FAILED = "Import failed. See brain.log in the Orion logs folder."


class _Params(BaseModel):
    path: str
    kind: Literal["claude_export", "about_me", "dump"]


class ImportRunner:
    def __init__(self, *, conn: sqlite3.Connection, client: OllamaClient, facts: FactStore, gate: ModelGate,
                 notify: Notify, imports_dir: Path, now: Callable[[], datetime]) -> None:
        self.conn = conn
        self._client = client
        self._facts = facts
        self._gate = gate
        self._notify = notify
        self._imports_dir = Path(imports_dir)
        self._now = now
        self._running = False
        self._task: asyncio.Task | None = None

    def fail_stale_jobs(self) -> int:
        cur = self.conn.execute(
            "UPDATE import_jobs SET status='failed', error='interrupted', finished_at=? WHERE status='running'",
            (iso(self._now()),))
        return cur.rowcount

    async def start(self, params: dict) -> dict:
        try:
            p = _Params.model_validate(params)
        except ValidationError as e:
            raise RpcError(INVALID_PARAMS, "Invalid params") from e
        try:
            path = check_import_path(Path(p.path), self._imports_dir)
            items = read_items(path)
        except ImportRejected as e:
            raise RpcError(INVALID_PARAMS, str(e)) from e
        if self._running:
            raise RpcError(APP_ERROR, "An import is already running.")
        self._running = True
        job_id = uuid.uuid4().hex
        try:
            self.conn.execute(
                "INSERT INTO import_jobs (id, path, kind, status, started_at) VALUES (?,?,?,'running',?)",
                (job_id, str(path), p.kind, iso(self._now())))
            self._task = asyncio.create_task(self._run(job_id, p.kind, items))
        except BaseException:
            self._running = False
            raise
        return {"job_id": job_id}

    async def shutdown(self) -> None:
        task = self._task
        if task is not None and not task.done():
            task.cancel()
            await asyncio.wait([task])

    async def wait_idle(self) -> None:
        task = self._task
        if task is not None:
            await asyncio.wait([task])

    def _update(self, job_id: str, **cols: object) -> None:
        sets = ", ".join(f"{k} = ?" for k in cols)
        self.conn.execute(f"UPDATE import_jobs SET {sets} WHERE id = ?", (*cols.values(), job_id))

    async def _run(self, job_id: str, kind: str, items: list[SourceItem]) -> None:
        origin = f"import:{kind}"
        try:
            pending = 0
            leftovers: list[SourceItem] = []
            cands = []
            for item in items:
                found, rest = parse_claude_lines(item)
                cands.extend(found)
                if rest.strip():
                    leftovers.append(SourceItem(item.source_id, rest))
            pending += self._facts.add_pending(vet(cands, origin=origin))
            chunks = chunk_prose(leftovers)
            total = len(chunks) + 1
            self._update(job_id, done=1, total=total, pending=pending)
            await self._notify("import.progress", {"job_id": job_id, "done": 1, "total": total})
            for n, chunk in enumerate(chunks, start=2):
                try:
                    found = await self._gate.run_background(lambda c=chunk: extract(self._client, c))
                    pending += self._facts.add_pending(vet(found, origin=origin))
                except OllamaError:
                    log.info("skipped chunk %d after model error", chunk.index)
                self._update(job_id, done=n, pending=pending)
                await self._notify("import.progress", {"job_id": job_id, "done": n, "total": total})
            self._update(job_id, status="done", finished_at=iso(self._now()))
            await self._notify("import.done", {"job_id": job_id, "pending": pending})
        except Exception as e:
            name = type(e).__name__
            log.error("import job failed: %s", name)
            try:
                self._update(job_id, status="failed", error=name, finished_at=iso(self._now()))
                await self._notify("import.error", {"job_id": job_id, "message": IMPORT_FAILED})
            except Exception:
                log.error("could not report import failure")
        finally:
            self._running = False
