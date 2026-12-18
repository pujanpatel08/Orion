"""Minimal checks for the grader DSL. Run: uv run python -m unittest test_grade.py"""

import json
import unittest
from zoneinfo import ZoneInfo

import grade
from bench_chat import first_sentence

CMDS = {c["id"]: c for c in json.loads((grade.EVAL_DIR / "commands.json").read_text())["commands"]}


def rec(calls=(), content=""):
    return {"tool_calls": [{"name": n, "arguments": a} for n, a in calls], "content": content}


class GradeTests(unittest.TestCase):
    def g(self, cid, r, tz=None):
        return grade.grade_one(CMDS[cid], r, tz)

    def test_two_calls_any_order_and_string_args(self):
        r = rec([("set_timer", '{"duration_seconds": 600}'), ("media_control", {"action": "pause"})])
        self.assertTrue(self.g(9, r)["pass"])

    def test_extra_call_not_optional_fails(self):
        r = rec([("media_control", {"action": "pause"}), ("open_app", {"name": "Music"})])
        self.assertFalse(self.g(1, r)["pass"])

    def test_optional_extra_allowed(self):
        r = rec([("open_app", {"name": "Spotify"}), ("play_music", {"query": "chill", "kind": "genre_or_mood"})])
        self.assertTrue(self.g(10, r)["pass"])

    def test_datetimes(self):
        ok = {"title": "Gym", "start": "2026-12-17T07:00:00-05:00", "end": "2026-12-17 08:00"}
        self.assertTrue(self.g(13, rec([("calendar_create_event", ok)]))["pass"])
        bad = dict(ok, start="2026-12-16T07:00")
        self.assertFalse(self.g(13, rec([("calendar_create_event", bad)]))["pass"])
        z = dict(ok, start="2026-12-17T12:00Z")  # 07:00 in New York
        self.assertFalse(self.g(13, rec([("calendar_create_event", z)]))["pass"])
        self.assertTrue(self.g(13, rec([("calendar_create_event", z)]), ZoneInfo("America/New_York"))["pass"])

    def test_date_in_and_has_on_list(self):
        r = rec([("calendar_list_events", {"start": "2026-12-17T00:00", "end": "2026-12-18T00:00"})])
        self.assertTrue(self.g(11, r)["pass"])
        r = rec([("email_draft", {"to": ["Alex@example.com"], "subject": "x", "body": "running late"})])
        self.assertTrue(self.g(18, r)["pass"])

    def test_number_as_string_and_no_tool(self):
        self.assertTrue(self.g(5, rec([("set_volume", {"level": "20"})]))["pass"])
        self.assertTrue(self.g(24, rec(content="That's 12.6."))["pass"])
        self.assertFalse(self.g(24, rec(content="About 13."))["pass"])
        self.assertFalse(self.g(26, rec([("web_search", {"query": "hi"})]))["pass"])

    def test_either_direct_answer(self):
        self.assertTrue(self.g(23, rec(content="It's 4:30 AM Thursday."))["pass"])

    def test_first_sentence(self):
        text = "Order a pizza. Done."
        self.assertEqual(first_sentence([(10, 6), (20, 14), (30, 15)], text, 40), (30, "punct+space"))
        self.assertEqual(first_sentence([(10, 3)], "Yo.", 50), (50, "punct_at_end"))
        self.assertEqual(first_sentence([(10, 2)], "yo", 50), (None, "no_boundary"))


if __name__ == "__main__":
    unittest.main()
