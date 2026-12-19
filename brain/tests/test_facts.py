import json
from datetime import UTC, datetime

import pytest

from orion_brain.db import connect
from orion_brain.memory.facts import FactError, FactStore, NewFact


@pytest.fixture
def conn(tmp_path):
    return connect(tmp_path / "o.sqlite")


@pytest.fixture
def store(conn):
    return FactStore(conn, now=lambda: datetime(2026, 12, 19, tzinfo=UTC))


def nf(text, **kw):
    base = dict(category="preference", text=text, evidence=text, confidence=0.9, sensitive=False, origin="import:about_me",
                source_path="about.md", source_chunk=0, source_sha256="0" * 64, evidence_start=0, evidence_end=len(text),
                valid_from=None, warning=None, default_keep=True)
    return NewFact(**{**base, **kw})


def test_add_pending_dedupes_by_folded_text(store):
    assert store.add_pending([nf("Takes coffee black."), nf("takes  coffee   BLACK.")]) == 1


def test_wire_shape(store):
    store.add_pending([nf("Takes coffee black.")])
    assert set(store.pending()[0]) == {"id", "category", "text", "evidence", "confidence", "sensitive", "warning",
                                       "default_keep", "origin", "source", "valid_from"}
    f = store.pending()[0]
    assert type(f["sensitive"]) is bool and type(f["default_keep"]) is bool and type(f["confidence"]) is float
    assert json.loads(json.dumps(f))["default_keep"] is True


def test_resolve_keep_edit_drop(store, conn):
    store.add_pending([nf("A fact one."), nf("A fact two."), nf("A fact three.")])
    by_text = {f["text"]: f["id"] for f in store.pending()}
    ids = [by_text["A fact one."], by_text["A fact two."], by_text["A fact three."]]
    assert store.resolve([{"id": ids[0], "action": "keep"}, {"id": ids[1], "action": "edit", "text": "Drinks oat lattes."},
                          {"id": ids[2], "action": "drop"}]) == (2, 1)
    assert store.pending() == []
    assert sorted(r["text"] for r in store.active()) == ["A fact one.", "Drinks oat lattes."]
    assert [r[0] for r in conn.execute("select action from memory_events order by id")] == ["create"] * 3 + ["keep", "edit", "drop"]


def test_resolve_is_atomic_on_bad_input(store):
    store.add_pending([nf("A fact one.")]); fid = store.pending()[0]["id"]
    with pytest.raises(FactError):
        store.resolve([{"id": fid, "action": "keep"}, {"id": "nope", "action": "drop"}])
    with pytest.raises(FactError):
        store.resolve([{"id": fid, "action": "edit", "text": "  "}])
    assert len(store.pending()) == 1


def test_dedupe_against_active(store):
    store.add_pending([nf("Takes coffee black.")]); store.resolve([{"id": store.pending()[0]["id"], "action": "keep"}])
    assert store.add_pending([nf("Takes coffee black.")]) == 0
