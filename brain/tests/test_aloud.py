"""Only a reply Orion's own code wrote may be spoken by an online voice."""
import pytest
from fakes import FakeOllama
from test_agent import FakeApp, make, run, tc  # noqa: F401
from orion_brain.aloud import is_fixed

pytestmark = pytest.mark.anyio
OSLO = {"place": "Oslo", "now": {"temp": 3, "sky": "cloudy"}, "days": [{"date": "2026-12-16", "high": 4, "low": 1, "sky": "cloudy", "rain": 0},
                                                                       {"date": "2026-12-17", "high": 4, "low": 1, "sky": "cloudy", "rain": 0}]}


def cloud(app):
    return [bool(p.get("cloud_ok")) for p in app.of("chat.delta")]


@pytest.mark.parametrize("tool, args, fixed", [
    ("media", {"action": "pause"}, True), ("media", {"action": "now_playing"}, False), ("media", {}, False),
    ("weather", {"place": "Oslo"}, True), ("weather", {"place": ""}, False), ("weather", {}, False),
    ("open_app", {"name": "Safari"}, True), ("set_volume", {"level": 40}, True),
    ("web_search", {"site": "google"}, False), ("look_up", {}, False), ("open_url", {}, False), ("cancel_timer", {}, False),
    ("list_timers", {}, False), ("create_reminder", {}, False), ("find_mail", {}, False), ("made_up", {}, False)])
def test_which_replies_are_fixed(tool, args, fixed):
    assert is_fixed(tool, args) is fixed


@pytest.mark.parametrize("text, result", [
    ("set the volume to 40", {}), ("what's 15% of 80", {}), ("open Safari", {}), ("pause the music", {}), ("set a timer for 5 minutes", {}),
    ("what can you do", {}), ("what's the weather in Oslo", OSLO)])
async def test_fixed_replies_may_go_out(make, text, result):  # noqa: F811
    svc, app, _ = make(FakeOllama(), FakeApp(results=[{"ok": True, "result": result}]))
    await run(svc, text)
    assert cloud(app) == [True]


@pytest.mark.parametrize("text, result", [
    ("search for chemo side effects", {}), ("open youtube", {}), ("what's playing", {"track": "Therapy Hour", "artist": "Some Show"}),
    ("what's the weather", {k: v for k, v in OSLO.items() if k != "place"}), ("what's in the news", {"headlines": [{"title": "Rain ahead"}]}),
    ("remind me to call the clinic tomorrow at 9", {}), ("open Safari and search for chemo side effects", {}),
    ("what's on the calendar today", {"events": [{"title": "Scan at the clinic", "start": "2026-12-16T21:00:00Z", "end": "2026-12-16T22:00:00Z"}]})])
async def test_replies_with_someones_words_stay(make, text, result):  # noqa: F811
    svc, app, _ = make(FakeOllama(replies=[["Okay."]] * 3), FakeApp(results=[{"ok": True, "result": result}] * 3))
    await run(svc, text)
    assert cloud(app) and not any(cloud(app))


@pytest.mark.parametrize("text", ["open divorce papers", "quit divorce papers", "minimize divorce papers", "quit Finder", "set the volume to 40", "what's the weather in Oslo"])
@pytest.mark.parametrize("error", ["no such app", "failed", "not allowed"])
async def test_a_failed_command_stays(make, text, error):  # noqa: F811
    """What the owner said may be no app at all, and the reply repeats it."""
    svc, app, _ = make(FakeOllama(replies=[["Hm."]] * 3), FakeApp(results=[{"ok": False, "error": error}] * 3))
    await run(svc, text)
    assert cloud(app) and not any(cloud(app))


async def test_nothing_the_model_writes_goes_out(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(tool_replies=[[tc("set_volume", level=30)]], replies=[["Honey never spoils. ", "Volume 40."], ["Done and dusted."]]))
    await run(svc, "tell me something odd")
    await run(svc, "make it a bit softer in here and tell me a joke")
    assert cloud(app) and not any(cloud(app))


async def test_a_fixed_reply_after_a_private_one_is_still_fixed(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(replies=[["Rough."]]))
    await run(svc, "I've been feeling sick")
    await run(svc, "set the volume to 40")
    assert cloud(app) == [False, True]


async def test_remembering_and_known_names_stay(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(), FakeApp(results=[{"ok": True, "result": {**OSLO, "place": "Marisol"}}]), remember=lambda f: True,
                       private_terms=lambda: frozenset({"marisol"}))
    await run(svc, "remember that the gate code is 4471")
    await run(svc, "what's the weather in Marisol")
    assert "in Marisol" in app.of("chat.delta")[-1]["text"] and cloud(app) == [False, False]
