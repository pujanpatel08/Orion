from datetime import UTC, datetime, timedelta

import pytest

from orion_brain.db import connect
from orion_brain.sessions import Msg, SessionStore

T0 = datetime(2026, 12, 16, 19, 30, tzinfo=UTC)


@pytest.fixture
def clock():
    return [T0]


@pytest.fixture
def store(tmp_path, clock):
    return SessionStore(connect(tmp_path / "o.sqlite"), now=lambda: clock[0])


def test_reuses_session_within_15_minutes(store, clock):
    a = store.current()
    store.add(a, "user", "hi")
    clock[0] = T0 + timedelta(seconds=899)
    assert store.current() == a


def test_new_session_at_900_seconds_idle(store, clock):
    a = store.current()
    store.add(a, "user", "hi")
    clock[0] = T0 + timedelta(seconds=900)
    assert store.current() != a


def test_idle_counts_from_the_last_message(store, clock):
    a = store.current()
    store.add(a, "user", "hi")
    clock[0] = T0 + timedelta(seconds=600)
    store.add(a, "assistant", "Hey.")
    clock[0] = T0 + timedelta(seconds=1400)
    assert store.current() == a


def test_new_session_after_mac_sleep(store, clock):
    a = store.current()
    store.add(a, "user", "hi")
    clock[0] = T0 + timedelta(hours=1)  # wall clock jumped while asleep
    assert store.current() != a


def test_history_is_oldest_first_and_capped(store):
    a = store.current()
    for i in range(40):
        store.add(a, "user" if i % 2 == 0 else "assistant", f"{i:02d}" + "x" * 1998)
    h = store.history(a)
    assert sum(len(m.content) for m in h) <= 60_000
    assert h[0].content.startswith("10") and h[-1].content.startswith("39")


def test_raw_messages_are_stored_verbatim(store):
    a = store.current()
    store.add(a, "user", "line one\n  line two ✓")
    assert store.history(a) == [Msg("user", "line one\n  line two ✓")]


def test_list_newest_first_with_titles(store, clock):
    long = "  plan the trip to Lisbon in March " + "x" * 80
    a = store.current(); store.add(a, "user", long)
    clock[0] = T0 + timedelta(seconds=901)
    b = store.current(); store.add(b, "user", "is 91 prime"); store.add(b, "assistant", "No.")
    out = store.list(10)
    assert [s.id for s in out] == [b, a]
    assert out[0].title == "is 91 prime"
    assert out[1].title == long.strip()[:60] and len(out[1].title) == 60


def test_list_skips_empty_and_respects_limit(store, clock):
    store.new()
    for i in range(3):
        clock[0] = T0 + timedelta(seconds=1000 * (i + 1))
        store.add(store.current(), "user", f"q{i}")
    assert [s.title for s in store.list(2)] == ["q2", "q1"]


def test_get_returns_messages_or_none(store):
    sid = store.current(); store.add(sid, "user", "hi"); store.add(sid, "assistant", "Hey.")
    msgs = store.get(sid)
    assert [(m.role, m.content) for m in msgs] == [("user", "hi"), ("assistant", "Hey.")]
    assert msgs[0].created_at == "2026-12-16T19:30:00.000+00:00"
    assert store.get("nope") is None


def test_new_becomes_current(store):
    old = store.current(); store.add(old, "user", "hi")
    fresh = store.new()
    assert fresh != old and store.current() == fresh


def test_touch_makes_an_old_session_current(store, clock):
    a = store.current(); store.add(a, "user", "first")
    clock[0] = T0 + timedelta(seconds=60)
    b = store.new(); store.add(b, "user", "second")
    clock[0] = T0 + timedelta(seconds=120)
    store.touch(a)
    assert store.current() == a and store.exists(a) and not store.exists("nope")


def test_taint_survives_a_restart(tmp_path, clock):
    from orion_brain.db import connect

    path = tmp_path / "t.sqlite"
    conn = connect(path)
    a = SessionStore(conn, now=lambda: clock[0])
    sid = a.new(); a.add(sid, "user", "hi")
    assert not a.is_tainted(sid)
    a.taint(sid)
    conn.close()
    b = SessionStore(connect(path), now=lambda: clock[0])
    assert b.is_tainted(sid) and not b.is_tainted("other")


def test_history_for_the_model_leaves_out_action_lines(store):
    """The model copies what it sees: an "[action] ..." line in its history becomes text it writes instead of a tool call."""
    s = store.current()
    store.add(s, "user", "copy this to my clipboard")
    store.add(s, "action", "[action] Write 'x' to clipboard: ok")
    store.add(s, "assistant", "Copied.")
    assert [m.content for m in store.history(s)] == ["copy this to my clipboard", "Copied."]
