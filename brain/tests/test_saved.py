"""Commands for later and routines: only the owner's own words are kept, and only clear ones."""
from datetime import datetime
from zoneinfo import ZoneInfo

import pytest
from fakes import FakeOllama
from orion_brain import saved
from orion_brain.agent import _is_brief
from orion_brain.router import route
from test_agent import FakeApp, make, run  # noqa: F401

pytestmark = pytest.mark.anyio
NOW = datetime(2026, 12, 16, 14, 30, tzinfo=ZoneInfo("America/New_York"))  # a Wednesday


def ask(text):
    return saved.ask(text, NOW, _is_brief)


@pytest.mark.parametrize("text, command, at, repeat", [
    ("pause the music in 20 minutes", "pause the music", "12-16 14:50", ""),
    ("in half an hour, lock my screen", "lock my screen", "12-16 15:00", ""),
    ("Hey Orion, at 5 open Spotify and set the volume to 30", "open Spotify and set the volume to 30", "12-16 17:00", ""),
    ("quit Slack at 6 pm", "quit Slack", "12-16 18:00", ""),
    ("turn on dark mode every night at 9", "turn on dark mode", "12-16 21:00", "daily"),
    ("every weekday at 8, brief me", "brief me", "12-17 08:00", "weekdays"),
    ("give me my briefing every morning at 7:30", "give me my briefing", "12-17 07:30", "daily"),
    ("every morning at 8 what's the weather", "what's the weather", "12-17 08:00", "daily"),
    ("tomorrow at 9 am, text Sam I'm running late", "text Sam I'm running late", "12-17 09:00", ""),
    ("every friday at 5 pm tell me a joke", "tell me a joke", "12-18 17:00", "friday"),
    ("read me the news at 8 am every day", "read me the news", "12-17 08:00", "daily"),
    ("tell me my battery level in 1 minute", "tell me my battery level", "12-16 14:31", ""),
    ("tell me a joke every friday at 5", "tell me a joke", "12-18 17:00", "friday"),
    ("call Mom at 5:30", "call Mom", "12-16 17:30", ""),
    ("play some jazz in 5 minutes", "play some jazz", "12-16 14:35", ""),
    ("start my day at 8", "start my day", "12-17 08:00", ""), ("brief me at 8 pm", "brief me", "12-16 20:00", ""),
    ("every day at 5 quit Slack", "quit Slack", "12-16 17:00", "daily"),
    ("run my movie night routine at 8 pm", "run my movie night routine", "12-16 20:00", ""),
])
def test_scheduled(text, command, at, repeat):
    a = ask(text)
    assert a and (a.kind, a.command, a.at.strftime("%m-%d %H:%M"), a.repeat) == ("schedule", command, at, repeat)


@pytest.mark.parametrize("text", [
    "tell me how to cook pasta in 20 minutes", "give me a recipe for dinner in 30 minutes", "show me flights from Boston tomorrow at 5", "tell me the weather at 5",
    "remind me to call Sam at 5", "at 5 remind me to call Sam", "add lunch to my calendar tomorrow at 1", "tomorrow at 3 lunch with Sam", "tomorrow at 3 call with Sam",
    "set a timer for 5 minutes", "set an alarm for 7 am", "at 7 am set an alarm", "what's the weather tomorrow at 5", "what's on my calendar at 5", "text Sam I'll be there at 5",
    "open Spotify", "search for flights tomorrow at 5", "play 5 songs", "what time is it", "open the document from yesterday", "at 5 guys they have good fries",
    "what do I have scheduled today", "set the volume to 5", "email Dana saying the meeting is at 4", "what happened at 5 pm", "when I say goodbye I feel sad", "if I say so"])
def test_not_scheduled(text):
    assert ask(text) is None


@pytest.mark.parametrize("text, name, command", [
    ("when I say movie time, close Slack and set the volume to 40", "movie time", "close Slack and set the volume to 40"),
    ("Whenever I say \"lights out\", turn on dark mode, then lock my screen", "lights out", "turn on dark mode, then lock my screen"),
    ("if I say focus then quit Messages", "focus", "quit Messages"),
    ("create a routine called work mode: open Xcode and open Safari", "work mode", "open Xcode and open Safari"),
    ("make a routine named wind down that pauses the music", "wind down", "pauses the music"),
    ("when I say goodnight turn on dark mode", "goodnight", "turn on dark mode"),
    ("when I say good night, sleep the screen", "good night", "sleep the screen"),
])
def test_routines(text, name, command):
    a = ask(text)
    assert a and (a.kind, a.name, a.command) == ("save", name, command)


@pytest.mark.parametrize("text, kind, name", [
    ("what routines do I have", "routines", ""), ("list my routines", "routines", ""), ("forget the movie time routine", "forget", "movie time"),
    ("delete my routine called focus", "forget", "focus"), ("what does the movie time routine do", "tell", "movie time"),
    ("what do you have scheduled", "list", ""), ("show my scheduled commands", "list", ""), ("cancel all my scheduled commands", "cancel", ""),
    ("when I say stop, open Spotify", "say", ""), ("when I say yes, quit Slack", "say", ""),
    ("when I say hi there, every day at 5 quit Slack", "say", ""), ("every 2 hours open Safari", "say", "")])
def test_the_rest(text, kind, name):
    a = ask(text)
    assert a and (a.kind, a.name) == (kind, name)


def sent(app):
    return [(r["tool"], r["tier"]) for r in app.of("action.run")]


LIST = {"ok": True, "result": {"commands": [{"id": "A", "command": "brief me", "at": "2026-12-17T13:00:00Z", "repeat": "weekdays"},
                                            {"id": "B", "command": "pause the music", "at": "2026-12-16T22:00:00Z"}]}}
ROUTINES = {"ok": True, "result": {"routines": [{"id": "R", "name": "movie time", "command": "close Slack"}]}}


async def test_saying_it_and_undoing_it(make):  # noqa: F811
    fake = FakeOllama()
    svc, app, _ = make(fake)
    await run(svc, "pause the music at 5")
    assert app.text() == "Okay, today at 5 PM: pause the music." and sent(app) == [("schedule_command", "auto")]
    await run(svc, "at 6 pm, text Sam I'm on my way")
    assert app.text().endswith("text Sam I'm on my way. I'll ask you before it goes.")
    await run(svc, "when I say movie time, close Slack")
    assert app.text().endswith('When you say "movie time", I\'ll do this: close Slack.') and sent(app)[-1] == ("save_routine", "auto")
    assert not fake.chat_bodies() and not any(p.get("cloud_ok") for p in app.of("chat.delta"))


async def test_listing_and_cancelling(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(), FakeApp(results=[LIST, LIST, {"ok": True, "result": {}}, ROUTINES, ROUTINES, {"ok": True, "result": {}}]))
    await run(svc, "what do you have scheduled")
    assert app.text() == 'I\'ll run "brief me" every weekday at 8 AM; "pause the music" today at 5 PM.'
    await run(svc, "cancel the scheduled briefing")
    assert app.of("action.run")[-1]["args"] == {"id": "A"} and app.text().endswith("Cancelled: brief me.")
    await run(svc, "what does the movie time routine do")
    assert app.text().endswith('"movie time" does this: close Slack.')
    await run(svc, "forget the movie time routine")
    assert app.of("action.run")[-1]["tool"] == "delete_routine" and app.text().endswith("Forgot movie time.")


async def test_a_due_command_runs_like_any_other_and_cannot_schedule(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(replies=[["Hm."]]))
    await run(svc, "pause the music", origin="scheduled")
    assert sent(app) == [("media", "auto")]
    await run(svc, "every day at 5 quit Slack", origin="scheduled")
    assert "schedule_command" not in [t for t, _ in sent(app)]


async def test_full(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(), FakeApp(results=[{"ok": False, "error": "too many saved"}]))
    await run(svc, "pause the music at 5")
    assert "Cancel one first" in app.text()


@pytest.mark.parametrize("text", ["tell me my battery level", "check the battery", "what's my battery percentage"])
def test_battery_is_read_not_guessed(text):
    assert route(text).tool == "mac_status"
