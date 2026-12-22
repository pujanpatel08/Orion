from datetime import datetime
from zoneinfo import ZoneInfo

import pytest

from orion_brain.dates import find, fix, repeats, say

NY = ZoneInfo("America/New_York")
NOW = datetime(2026, 12, 21, 15, 0, tzinfo=NY)  # a Monday, 3 pm


@pytest.mark.parametrize(("text", "want"), [
    ("call mom tomorrow at 8am", "2026-12-22T08:00"),
    ("call mom tomorrow at 8 a.m.", "2026-12-22T08:00"),
    ("tomorrow morning", "2026-12-22T09:00"),
    ("tomorrow morning at 8", "2026-12-22T08:00"),
    ("tomorrow night", "2026-12-22T20:00"),
    ("tonight", "2026-12-21T20:00"),
    ("at 8 tonight", "2026-12-21T20:00"),
    ("this evening", "2026-12-21T18:00"),
    ("at 7", "2026-12-21T19:00"),            # 7 am is gone
    ("at 5", "2026-12-21T17:00"),
    ("at five", "2026-12-21T17:00"),
    ("at 2pm", "2026-12-22T14:00"),          # already past today
    ("at 5:30", "2026-12-21T17:30"),
    ("at 17:45", "2026-12-21T17:45"),
    ("tomorrow at 5", "2026-12-22T17:00"),
    ("tomorrow at 10", "2026-12-22T10:00"),
    ("at noon", "2026-12-22T12:00"),
    ("at midnight", "2026-12-22T00:00"),
    ("on the 3rd at noon", "2027-01-03T12:00"),
    ("on the 31st at noon", "2026-12-31T12:00"),
    ("January 5th at 10am", "2027-01-05T10:00"),
    ("on Jan 5 at 10am", "2027-01-05T10:00"),
    ("the 5th of January at 10am", "2027-01-05T10:00"),
    ("on 1/5 at 10am", "2027-01-05T10:00"),
    ("December 24 at 6pm", "2026-12-24T18:00"),
    ("on Wednesday at 3pm", "2026-12-23T15:00"),
    ("Monday at 9am", "2026-12-28T09:00"),
    ("next Tuesday at 9am", "2026-12-29T09:00"),
    ("this Friday at 4pm", "2026-12-25T16:00"),
    ("Tuesday the 29th at 4pm", "2026-12-29T16:00"),
    ("on Tuesday the 22nd at 4pm", "2026-12-22T16:00"),
    ("on Friday the 22nd at 4pm", None),     # not a Friday
    ("the day after tomorrow at 1pm", "2026-12-23T13:00"),
    ("in 2 hours", "2026-12-21T17:00"),
    ("in half an hour", "2026-12-21T15:30"),
    ("in an hour and a half", "2026-12-21T16:30"),
    ("20 minutes from now", "2026-12-21T15:20"),
    ("game night Saturday at 7pm", "2026-12-26T19:00"),
    ("dinner on Friday at 7", "2026-12-25T19:00"),
    ("breakfast tomorrow at 6", "2026-12-22T06:00"),
    ("Friday night", "2026-12-25T20:00"),
    ("at 8 in the morning", "2026-12-22T08:00"),
    ("in 3 days", "2026-12-24T09:00"),
    ("in a week", "2026-12-28T09:00"),
])
def test_find(text, want):
    w = find(text, NOW)
    assert (w and w.start.strftime("%Y-%m-%dT%H:%M")) == want


@pytest.mark.parametrize("text", [
    "water the plants", "look at 3 apartments", "read the 3rd chapter", "buy tickets for Friday's game",
    "call mom at 5pm and text dad at 6pm", "lunch tomorrow or Friday", "every Monday at 9am", "a week from Friday",
    "an hour before the show at 8pm", "half past 3", "February 30 at noon", "at 25:00", "at 13pm",
    "tomorrow at midnight", "",
])
def test_gives_up_rather_than_guess(text):
    assert find(text, NOW) is None


@pytest.mark.parametrize(("text", "minutes"), [
    ("Friday at 4pm for an hour", 60), ("a 30 minute call on Wednesday at 3pm", 30), ("tomorrow from 2 to 4pm", 120),
    ("tomorrow 11 to 1pm", 120), ("tomorrow at 3pm for an hour and a half", 90), ("tomorrow at 3pm", None),
])
def test_length(text, minutes):
    assert find(text, NOW).minutes == minutes


def test_past_and_vague_are_marked():
    assert find("today at 2pm", NOW).past
    w = find("next week", NOW)
    assert w.vague and (w.start.date().isoformat(), w.days) == ("2026-12-28", 7)
    assert find("this weekend", NOW).start.date().isoformat() == "2026-12-26"


def test_clock_change_keeps_the_wall_time():
    w = find("tomorrow at 9am", datetime(2027, 3, 13, 12, tzinfo=NY))
    assert w.start.isoformat() == "2027-03-14T09:00:00-04:00"


def test_say():
    assert say(find("at 5", NOW).start, NOW) == "today at 5 PM"
    assert say(find("tomorrow at 8:30am", NOW).start, NOW) == "tomorrow at 8:30 AM"
    assert say(find("January 5 at 10am", NOW).start, NOW) == "Tuesday, January 5 at 10 AM"


def test_repeats():
    assert repeats("remind me every day at 9") and repeats("remind me on Mondays to run")
    assert not repeats("remind me to email everyone on Monday")


BAD = "2026-12-21T15:00:00-05:00"


@pytest.mark.parametrize(("tool", "args", "text", "want"), [
    ("create_reminder", {"title": "x", "due": "2026-12-22T12:00:00-05:00"}, "could you remind me on the 3rd at noon to pay", {"due": "2027-01-03T12:00:00-05:00"}),
    ("create_reminder", {"title": "x"}, "I need a reminder tomorrow at 8am", {"due": "2026-12-22T08:00:00-05:00"}),
    ("create_event", {"title": "x", "start": BAD}, "dinner Friday at 7pm, add it for 2 hours", {"start": "2026-12-25T19:00:00-05:00", "duration_minutes": 120}),
    ("create_event", {"title": "x", "start": BAD, "end": "2026-12-21T17:00:00-05:00"}, "add dinner Friday at 7pm",
     {"start": "2026-12-25T19:00:00-05:00", "end": "2026-12-25T21:00:00-05:00"}),
    ("create_event", {"title": "x", "start": "2026-12-25T10:00:00-05:00"}, "noon", {"start": "2026-12-25T12:00:00-05:00"}),  # an answer keeps the day
    ("list_events", {"start": BAD, "end": BAD}, "what's on my calendar tomorrow", {"start": "2026-12-22T00:00:00-05:00", "end": "2026-12-23T00:00:00-05:00"}),
    ("list_events", {"start": BAD, "end": BAD}, "anything next week?", {"start": "2026-12-28T00:00:00-05:00", "end": "2027-01-04T00:00:00-05:00"}),
])
def test_fix(tool, args, text, want):
    got = fix(tool, args, text, NOW)
    assert {k: got[k] for k in want} == want


def test_fix_leaves_the_rest_alone():
    for text in ("water the plants", "at 5pm and at 6pm", "next week sometime add x"):
        a = {"title": "x", "due": BAD}
        assert fix("create_reminder", a, text, NOW) == a
    assert fix("open_app", {"name": "x"}, "tomorrow at 5pm", NOW) == {"name": "x"}
