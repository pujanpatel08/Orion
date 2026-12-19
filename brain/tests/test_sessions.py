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
