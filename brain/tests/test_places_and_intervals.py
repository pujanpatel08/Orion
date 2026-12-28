from datetime import datetime

import pytest
from fakes import FakeOllama
from orion_brain import interval, places
from test_agent import FakeApp, make, run  # noqa: F401

pytestmark = pytest.mark.anyio

PROJECTS = ["~/Code/Garden_Planner", "~/Code/compass-ai", "~/Code/compass-web", "~/Code/Tidepool"]


@pytest.mark.parametrize("text,expect", [
    ("open my garden planner project", ("project", "garden planner", False)),
    ("pull up the Tidepool repo", ("project", "Tidepool", False)),
    ("show me the taxes folder in Finder", ("folder", "taxes", False)),
    ("open the folder called old photos", ("folder", "old photos", False)),
    ("open my downloads", ("folder", "downloads", False)),
    ("where's my Tidepool project", ("project", "Tidepool", True)),
    ("what projects do I have", ("project", "", False)), ("list my projects", ("project", "", False)),
])
def test_places(text, expect):
    a = places.ask(text)
    assert (a.kind, a.name, a.where) == expect


@pytest.mark.parametrize("text", ["open Spotify", "open a new folder", "open the first project", "open my music", "find the trip pdf", "open the project and email it",
                                  "how is my science project going", "open my desktop"])
def test_not_places(text):
    assert places.ask(text) is None


def test_matching_goes_from_exact_to_close():
    assert places.match("garden planner", PROJECTS) == PROJECTS[:1]
    assert places.match("compass", PROJECTS) == PROJECTS[1:3]
    assert places.match("tide pool", PROJECTS) == PROJECTS[3:]
    assert places.match("compass eye", PROJECTS) == PROJECTS[1:3]
    assert places.match("tide pull", PROJECTS) == PROJECTS[3:]
    assert places.match("zebra", PROJECTS) == []


def files(*ps):
    return {"ok": True, "result": {"files": [{"name": p.split("/")[-1], "path": p} for p in ps]}}


OK = {"ok": True, "result": {}}


def sent(app):
    return [(r["tool"], r["args"].get("path") or r["args"].get("kind"), r["tier"]) for r in app.of("action.run")]


async def test_a_project_opens_by_name(make):
    fake = FakeOllama()
    svc, app, _ = make(fake, FakeApp(results=[files(*PROJECTS), OK]))
    await run(svc, "Hey Orion, open my garden planner project")
    assert sent(app) == [("find_files", "project", "auto"), ("open_file", PROJECTS[0], "auto")]
    assert app.text() == "Opening Garden_Planner." and not fake.chat_bodies()


async def test_a_close_spelling_asks(make):
    svc, app, _ = make(FakeOllama(), FakeApp(results=[files(*PROJECTS), OK]))
    await run(svc, "open my tide pull project")
    assert sent(app)[1] == ("open_file", PROJECTS[3], "confirm")


async def test_several_are_listed_and_picked(make):
    svc, app, _ = make(FakeOllama(), FakeApp(results=[files(*PROJECTS), OK]))
    await run(svc, "open the compass project")
    assert len(sent(app)) == 1 and "I found 2" in app.text()
    await run(svc, "open the second one")
    assert sent(app)[1][:2] == ("open_file", PROJECTS[2])


async def test_standard_folders_need_no_search(make):
    svc, app, _ = make(FakeOllama(), FakeApp(results=[OK]))
    await run(svc, "go to my downloads folder")
    assert sent(app) == [("open_file", "~/Downloads", "auto")]


async def test_listing_projects(make):
    svc, app, _ = make(FakeOllama(), FakeApp(results=[files(*PROJECTS[:2])]))
    await run(svc, "what projects do I have")
    assert app.text() == "You have 2 projects: Garden_Planner and compass-ai."


@pytest.mark.parametrize("text,minutes,what", [
    ("remind me to drink water every two hours", 120, "drink water"), ("remind me every 45 minutes to stretch", 45, "stretch"),
    ("every hour, remind me to stand up", 60, "stand up"), ("remind me to blink every half hour", 30, "blink"),
    ("remind me to walk every hour and a half", 90, "walk"), ("set a reminder to check the oven every 10 minutes", 10, "check the oven"),
    ("remind me hourly to stand up", 60, "stand up"), ("remind me about posture every other hour", 120, "posture"),
    ("remind me to walk every 2 and a half hours", None, None), ("remind me to pay rent every month", None, None),
    ("remind me to water the plants every three days", None, None), ("remind me to call Mom at 5", None, None),
    ("remind me to stretch every hour and open Spotify", None, None),
])
def test_intervals(text, minutes, what):
    a = interval.ask(text)
    assert (a and (a.minutes, a.text)) == (minutes and (minutes, what))


@pytest.mark.parametrize("text,has", [("remind me to stretch every minute", "shortest"), ("remind me to drink water every hour until bedtime", "catch the times"),
                                      ("remind me every hour to drink water between breakfast and lunch", "catch the times"),
                                      ("remind me to stretch every hour until 12:30", "over before")])
def test_what_it_cannot_do_is_said(text, has):
    a = interval.ask(text, datetime(2026, 1, 5, 12, 10))
    assert a.kind == "say" and has in a.text


@pytest.mark.parametrize("text,start,end,weekdays,left", [
    ("remind me to drink water every hour from 9 to 5", 540, 1020, False, None), ("every 30 minutes between 1 and 4, remind me to stretch", 780, 960, False, None),
    ("remind me every hour from 9:30 am to noon to stand up", 570, 720, False, None), ("remind me to stretch every hour from 10pm to 6am", 1320, 360, False, None),
    ("remind me to stretch every hour on weekdays from 9 to 5", 540, 1020, True, None), ("remind me to stretch every hour until 6", None, None, False, 350),
    ("remind me to check the oven every 10 minutes for the next hour", None, None, False, 60), ("remind me every hour until midnight to stand up", None, None, False, 710),
    ("remind me to stretch every hour from nine to five on weekdays", 540, 1020, True, None),
])
def test_set_hours(text, start, end, weekdays, left):
    a = interval.ask(text, datetime(2026, 1, 5, 12, 10))
    assert (a.kind, a.start, a.end, a.weekdays, a.for_minutes) == ("set", start, end, weekdays, left) and a.text in ("drink water", "stretch", "stand up", "check the oven")


async def test_set_hours_are_said_back(make):
    svc, app, _ = make(FakeOllama(), FakeApp(results=[OK, {"ok": True, "result": {"reminders": [{"id": "A", "text": "stretch", "minutes": 60, "start": 540, "end": 1020, "weekdays": True}]}}]))
    await run(svc, "remind me to stretch every hour from 9 to 5 on weekdays")
    assert "every hour from 9 am to 5 pm on weekdays: stretch." in app.text()
    await run(svc, "what are you reminding me about")
    assert app.text().count("from 9 am to 5 pm on weekdays") == 2


async def test_quitting_a_closed_app(make):
    svc, app, _ = make(FakeOllama(), FakeApp(results=[{"ok": False, "error": "no such app", "result": {"closest": ["Notes"]}}]))
    await run(svc, "quit Music")
    assert app.text() == "Music isn't open."


REM = {"ok": True, "result": {"reminders": [{"id": "A", "text": "drink water", "minutes": 120}, {"id": "B", "text": "stretch", "minutes": 45}]}}


async def test_reminders_are_set_listed_and_stopped(make):
    fake = FakeOllama()
    svc, app, _ = make(fake, FakeApp(results=[OK, REM, REM, OK, REM, REM, OK, OK]))
    for t in ("Remind me to drink water every two hours.", "what are you reminding me about?", "stop reminding me to drink water",
              "stop reminding me about the oven", "stop reminding me"):
        await run(svc, t)
    runs = [(r["tool"], r["args"], r["tier"]) for r in app.of("action.run")]
    assert runs[0] == ("repeat_reminder", {"text": "drink water", "minutes": 120, "start": None, "end": None, "weekdays": False, "for_minutes": None}, "auto")
    assert [r for r in runs if r[0] == "stop_repeating"] == [("stop_repeating", {"id": i}, "auto") for i in "AAB"]
    assert "every 45 minutes: stretch" in app.text() and "not repeating anything about the oven" in app.text()
    assert not fake.chat_bodies()
