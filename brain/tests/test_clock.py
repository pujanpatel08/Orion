import time
from datetime import datetime
from zoneinfo import ZoneInfo, available_timezones

import pytest

from orion_brain.clock import ALIASES, answer_clock

NOW = datetime(2026, 12, 16, 14, 30, tzinfo=ZoneInfo("America/New_York"))


@pytest.mark.parametrize("q,expected", [
    ("what time is it in tokyo rn", "Thursday, December 17, 4:30 AM in Tokyo (tomorrow for you)."),
    ("whats the time in NYC", "Same as here: Wednesday, December 16, 2:30 PM."),
    ("what time is it in mumbai", "Thursday, December 17, 1:00 AM in Mumbai (tomorrow for you)."),
    ("time in beijing right now?", "Thursday, December 17, 3:30 AM in Beijing (tomorrow for you)."),
    ("what time is it in LA", "Wednesday, December 16, 11:30 AM in Los Angeles."),
    ("what time is it in sf", "Wednesday, December 16, 11:30 AM in Los Angeles."),
    ("what time is it in london", "Wednesday, December 16, 7:30 PM in London."),
    ("yo what time's it in dubai", "Wednesday, December 16, 11:30 PM in Dubai."),
    ("whats the date in sydney", "Thursday, December 17, 6:30 AM in Sydney (tomorrow for you)."),
    ("what time is it in tokio", "Thursday, December 17, 4:30 AM in Tokyo (tomorrow for you)."),
    ("what time is it in londn", "Wednesday, December 16, 7:30 PM in London."),
    ("what time is it in mumbia", "Thursday, December 17, 1:00 AM in Mumbai (tomorrow for you)."),
    ("what time is it", "2:30 PM."),
    ("what's today's date", "Wednesday, December 16."),
    ("what day of the week is it", "Wednesday, December 16."),
    ("what time is it in australia", "Which city in Australia? It has more than one time zone."),
    ("what time is it in the us", "Which city in the US? It has more than one time zone."),
    ("what time is it in ist", "Which city? IST could mean India, Israel or Ireland."),
    ("what time is it in narnia", "Which city is Narnia near? I don't know its time zone."),
])
def test_clock_answers(q, expected):
    assert answer_clock(q, NOW) == expected


@pytest.mark.parametrize("q", ["what time is the knicks game tonight", "what time does target close",
                               "what day is the meeting", "how much time do i have",
                               "remind me what time my flight is", "play some drake"])
def test_not_a_clock_question(q):
    assert answer_clock(q, NOW) is None


def test_long_input_does_not_backtrack():
    start = time.perf_counter()
    assert answer_clock("what time is it in a" + " " * 20_000 + "1", NOW) == "2:30 PM."
    assert answer_clock("x " * 10_000 + "what time is it in tokyo", NOW) == \
        "Thursday, December 17, 4:30 AM in Tokyo (tomorrow for you)."
    assert time.perf_counter() - start < 1.0


def test_every_alias_is_a_real_zone():
    assert set(ALIASES.values()) <= available_timezones()
