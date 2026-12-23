"""Everyday requests, the way a person says them, and what Orion must do with each."""
import random
from datetime import datetime
from zoneinfo import ZoneInfo

import pytest

from fakes import FakeOllama
from orion_brain import reports
from orion_brain.ollama import ToolCall
from orion_brain.honesty import unbacked
from orion_brain.privacy import is_personal, own_words, private_terms
from orion_brain.quick import quick_answer
from orion_brain.router import route
from test_agent import FakeApp, make, run, tc  # noqa: F401

pytestmark = pytest.mark.anyio
NOW = datetime(2026, 12, 22, 19, 45, tzinfo=ZoneInfo("America/New_York"))


def steps(text):
    f, out = route(text, NOW), []
    while f:
        out.append((f.tool, f.args))
        f = f.after
    return out


def win(action, app=""):
    return ("window", {"action": action, "app": app})


def search(q, site, **kw):
    return ("web_search", {"query": q, "site": site, **kw})


@pytest.mark.parametrize("text,expect", [
    # the owner's own words on 2026-12-22
    ("Um, find a video on Avengers Doomsday.", [search("Avengers Doomsday", "youtube")]),
    ("You know what? Close the YouTube tab and minimize Chrome.", [("close_tab", {"site": "YouTube"}), win("minimize", "Chrome")]),
    ("Chrome is not minimized. Minimize chrome.", [win("minimize", "Chrome")]),
    ("Open YouTube and Chrome.", [("open_url", {"url": "https://www.youtube.com"}), ("open_app", {"name": "Chrome"})]),
    ("Hey Orion, minimize Chrome.", [win("minimize", "Chrome")]),
    # windows
    ("hide everything", [win("minimize_all")]),
    ("show me the desktop", [win("minimize_all")]),
    ("put Safari on the left half", [win("left", "Safari")]),
    ("make this full screen", [win("fullscreen")]),
    ("put Chrome on the left and Notes on the right", [win("left", "Chrome"), win("right", "Notes")]),
    ("bring back Chrome", [("open_app", {"name": "Chrome"})]),
    ("pull up Spotify", [("open_app", {"name": "Spotify"})]),
    # finding and playing
    ("play a video about black holes", [search("black holes", "youtube", play=True)]),
    ("open youtube and search for lofi beats", [search("lofi beats", "youtube")]),
    ("find the Dune trailer on youtube", [search("the Dune trailer", "youtube")]),
    ("play some Drake", [search("Drake", "spotify")]),
    ("google best pizza in new york", [search("best pizza in new york", "google")]),
    ("find coffee near me", [search("coffee near me", "maps")]),
    ("directions to JFK airport", [search("JFK airport", "directions")]),
    ("search amazon for usb c cables", [search("usb c cables", "amazon")]),
    # knowing things
    ("what's the weather", [("weather", {})]),
    ("will it rain tomorrow", [("weather", {})]),
    ("what's the weather in Boston on Friday", [("weather", {"place": "Boston"})]),
    ("what's on my calendar today", [("list_events", {"start": "2026-12-22T00:00:00-05:00", "end": "2026-12-23T00:00:00-05:00"})]),
    ("am I free on Friday", [("list_events", {"start": "2026-12-25T00:00:00-05:00", "end": "2026-12-26T00:00:00-05:00"})]),
    ("what are my reminders", [("list_reminders", {})]),
    ("what's the news", [("look_up", {})]),
    ("what's the latest on Nvidia", [("look_up", {"query": "Nvidia"})]),
    ("how much battery do I have left", [("mac_status", {})]),
    ("run a systems check", [("mac_status", {})]),
    # the Mac
    ("lock my Mac", [("mac_control", {"action": "lock_screen"})]),
    ("turn on dark mode", [("mac_control", {"action": "dark_mode"})]),
    ("take a screenshot", [("mac_control", {"action": "screenshot"})]),
    ("set the brightness to 50 percent", [("mac_control", {"action": "brightness", "level": 50})]),
    ("turn the music down a bit", [("set_volume", {"delta": -10})]),
    ("run my movie night shortcut", [("run_shortcut", {"name": "movie night"})]),
    ("take a note that the garage code changed", [("create_note", {"text": "The garage code changed"})]),
    ("open Spotify, turn it down, and hide everything", [("open_app", {"name": "Spotify"}), ("set_volume", {"delta": -10}), win("minimize_all")]),
    ("put chrome and notes side by side", [win("left", "Chrome"), win("right", "Notes")]),
    ("could you get Chrome out of my way", [win("minimize", "Chrome")]),
    ("it's too bright in here", [("mac_control", {"action": "brightness", "delta": -20})]),
    ("Orion, put on some music for me to work to", [("media", {"action": "play"})]),
    ("turn off the lights in my bedroom", [("run_shortcut", {"name": "bedroom lights off"})]),
    ("do I have time for lunch tomorrow", [("list_events", {"start": "2026-12-23T00:00:00-05:00", "end": "2026-12-24T00:00:00-05:00"})]),
    # for the model, or for nobody
    ("play chess with me", []), ("watch the game", []), ("play that again", []), ("search for my resume", []),
    ("what do I have to do for homework", []), ("pull up the Anthropic website", []), ("find the slides from last week", []),
    ("minimize the risk of failure in my plan", []), ("I closed Chrome and it still minimized", []), ("text Sam that I'm late", []),
    ("what's the weather like when you're a robot", []), ("play it", []), ("lock in a time with Sam", []),
])
def test_everyday(text, expect):
    assert steps(text) == expect


@pytest.mark.parametrize("text,answer", [
    ("what's 15% of 80", "12."), ("20 percent tip on $54.60", "$10.92, so $65.52 in all."), ("12 times 12", "144."),
    ("what is 1,000 divided by 8?", "125."), ("30% off 80", "56."), ("split $84 between 3 people", "$28.00 each."),
    ("convert 5 miles to km", "8.05 kilometers."), ("how many ounces in a cup", None), ("72 f to c", "22.2 degrees Celsius."),
    ("how many feet are in a mile", "5,280 feet."), ("5 divided by 0", "That one doesn't have an answer."), ("square root of 144", "12."),
    ("what is love", None), ("open 3 tabs", None), ("5 to 10 minutes", None),
])
def test_quick_answers(text, answer):
    assert quick_answer(text) == answer


def test_coin():
    assert quick_answer("flip a coin", random.Random(1)) in ("Heads.", "Tails.")


# ---- whole turns

async def test_the_owners_screenshot_needs_no_model(make):
    fake = FakeOllama()
    svc, app, _ = make(fake)
    await run(svc, "You know what? Close the YouTube tab and minimize Chrome.", origin="wake")
    assert [r["tool"] for r in app.of("action.run")] == ["close_tab", "window"]
    assert app.text() == "Closed the YouTube tab. Chrome is minimized."
    assert fake.chat_bodies() == []


async def test_a_hidden_window_is_not_called_minimized(make):
    svc, app, _ = make(FakeOllama(), FakeApp(results=[{"ok": True, "result": {"hidden": True}}]))
    await run(svc, "minimize Notes")
    assert app.text() == "I hid Notes."


async def test_wrong_tool_never_reaches_the_app(make):
    """What happened on build 78: the model answered "minimize" with close_tab, and "find" with the clipboard."""
    fake = FakeOllama(tool_replies=[[tc("close_tab", site="youtube")]], replies=[["Chrome is minimized now."]])
    svc, app, _ = make(fake)
    await run(svc, "could you minimize whatever I have open at the moment")
    assert app.of("action.run") == []
    assert app.text() == "I can't do that yet."


async def test_half_done_is_said_as_half_done(make):
    fake = FakeOllama(tool_replies=[[tc("set_volume", level=20)]], replies=[["Got it. Volume's at 20 and I've texted Sam."]])
    svc, app, _ = make(fake)
    await run(svc, "volume to 20 for me please and text Sam that I'm late")
    assert "texted" not in app.text()


async def test_declined_action_is_not_claimed(make):
    fake = FakeOllama(tool_replies=[[ToolCall("open_app", {"name": "Notes"})]], replies=[["Notes is open."]])
    svc, app, _ = make(fake, FakeApp(results=[{"ok": False, "error": "declined"}]))
    await run(svc, "can you open the thing I write in")
    assert app.text() == "I can't do that yet."


@pytest.mark.parametrize("sentence,owner,done,bad", [
    ("Chrome is now minimized and that tab's closed.", "close the tab and minimize Chrome", ["Close the YouTube tab"], True),
    ("Minimize it now.", "minimize chrome", [], True),
    ("I'll search for that video.", "find a video", [], True),
    ("You've got 15 minutes of free time tomorrow.", "do I have a gap tomorrow", [], True),
    ("Your calendar is empty for today.", "what should I do today", [], True),
    ("Your calendar is empty for today.", "am I busy today", ["Check your calendar"], False),
    ("I just placed Chrome on the left.", "put Chrome beside Notes", [], True),
    ("Closed the tab.", "close the tab", ["Close the YouTube tab"], False),
    ("I can't minimize windows.", "minimize chrome", [], False),
    ("Want me to open it?", "open the report", [], False),
    ("The bank closes at five.", "what time does the bank close", [], False),
    ("I couldn't find it.", "find my resume", [], False),
    ("Dune is about a desert planet.", "find out what Dune is about", [], False),
])
def test_unbacked(sentence, owner, done, bad):
    assert unbacked(sentence, owner, done) is bad


@pytest.mark.parametrize("text,say", [
    ("text Sam that I'm running late", "I can't send texts yet."), ("send an email to my boss", "I can't send email yet."),
    ("send Sam a text", "I can't send texts yet."), ("call mom", "I can't make calls yet."), ("order me a pizza", "I can't order things yet."),
])
async def test_what_it_cannot_do_is_one_plain_line(make, text, say):
    fake = FakeOllama()
    svc, app, _ = make(fake)
    await run(svc, text)
    assert app.text() == say and fake.chat_bodies() == []


@pytest.mark.parametrize("text", [
    "put chrome and notes side by side", "get chrome out of my way", "it's too bright in here", "it's too loud", "put on some music",
    "turn off the lights", "good night", "play some music for me to work to", "it's too quiet", "switch off the bedroom lights", "show me the desktop",
])
async def test_rule_commands_never_ask(make, text):
    svc, app, _ = make(FakeOllama())
    await run(svc, text)
    assert app.of("action.run") and {r["tier"] for r in app.of("action.run")} == {"auto"}


async def test_a_guessed_place_becomes_here(make):
    fake = FakeOllama(tool_replies=[[tc("weather", place="America/New_York")]], replies=[["Cold."]])
    svc, app, _ = make(fake)
    await run(svc, "should I wear a coat for the walk")
    assert app.of("action.run")[0]["args"]["place"] == ""


@pytest.mark.parametrize("place,sent", [("Boston, MA", "Boston"), ("Boston Maya Lind", ""), (", Maya", ""), ("/x", ""), ("Bos", "")])
async def test_only_the_owners_word_for_a_place_is_sent(make, place, sent):
    svc, app, _ = make(FakeOllama(tool_replies=[[tc("weather", place=place)]], replies=[["Cold."]]))
    await run(svc, "should I wear a coat for my walk around Boston")
    assert app.of("action.run")[0]["args"]["place"] == sent


async def test_a_personal_place_asks_first(make):
    svc, app, _ = make(FakeOllama(), private_terms=lambda: frozenset({"maya"}))
    await run(svc, "what's the weather at 12 Oak Hill Road")
    await run(svc, "what's the weather in Maya")
    assert [r["reason"] for r in app.of("action.run")] == ["personal", "personal"]


OWN = "tell me who won the last super bowl"


@pytest.mark.parametrize("query,tier,sent", [
    ("last super bowl", "auto", "last super bowl"), ("Super Bowl", "auto", "super bowl"),
    # reworded: only the owner's words go out, never the added one
    ("last super bowl winner", "auto", OWN), ("super bowl 4821", "auto", OWN), ("super bowl Dentist", "auto", OWN),
    ("Dentist 4821 bowl", "confirm", "Dentist 4821 bowl"), ("NFL champions", "confirm", "NFL champions"), ("won maya", "confirm", "won maya"),
])
async def test_after_reading_only_the_owners_own_words_skip_the_card(make, query, tier, sent):
    fake = FakeOllama(tool_replies=[[tc("look_up", query=query)]], replies=[["I couldn't find it."]])
    svc, app, _ = make(fake, FakeApp(results=[{"ok": True, "result": {"events": [{"title": "Dentist 4821", "start": "2026-12-16T18:00:00-05:00"}]}}]),
                       private_terms=lambda: frozenset({"maya"}))
    await run(svc, "what's on my calendar today")
    assert svc._sessions.is_tainted(svc._sessions.current())
    await run(svc, OWN)
    r = app.of("action.run")[-1]
    assert (r["tool"], r["tier"], r["args"]["query"]) == ("look_up", tier, sent)


@pytest.mark.parametrize("query,sent", [
    ("bowl super last", "last super bowl"), ("super super bowl bowl bowl", "super bowl"), ("super\u200b bowl \U0001F9B7..--..", "super bowl"),
    ("super/bowl?x=1#a", None), ("", None), ("\U0001F9B7", None), ("dr. maya's", "Dr. Maya's"), ("c++ 3.5", "C++ 3.5"),
])
def test_a_search_is_rebuilt_from_the_owners_words(query, sent):
    assert own_words(query, "My knee hurts, so who won the last super bowl, the C++ 3.5 one, with Dr. Maya's team?") in (sent, sent and sent.replace("Dr.", "Dr"))


def test_the_rest_of_the_sentence_stays_here():
    assert own_words("super bowl winner", "I'm at the clinic with a rash, who won the super bowl") == "who won the super bowl"
    # a profile detail in the same clause is left out
    assert own_words("super bowl winner", "who won the super bowl Maya watched", frozenset({"maya"})) == "super bowl"


async def test_own_words_do_not_unlock_other_actions(make):
    fake = FakeOllama(tool_replies=[[ToolCall("open_app", {"name": "Notes"})]], replies=[["Okay."]])
    svc, app, _ = make(fake, FakeApp(results=[{"ok": True, "result": {"events": [{"title": "X", "start": "2026-12-16T18:00:00-05:00"}]}}]))
    await run(svc, "what's on my calendar today")
    await run(svc, "could we maybe start working in Notes now")
    assert app.of("action.run")[-1]["tier"] == "confirm"


async def test_a_second_search_in_one_turn_puts_up_no_card(make):
    fake = FakeOllama(tool_replies=[[tc("look_up", query="super bowl")], [tc("look_up", query="super bowl winner")]], replies=[["I couldn't find it."]])
    svc, app, _ = make(fake, FakeApp(results=[{"ok": True, "result": {"headlines": [{"title": "Other"}]}}]))
    await run(svc, "who took the last super bowl")
    assert [r["tier"] for r in app.of("action.run")] == ["auto"]


async def test_no_browser_search_nobody_asked_for_after_a_lookup(make):
    fake = FakeOllama(tool_replies=[[tc("look_up", query="super bowl")], [tc("web_search", query="super bowl")]], replies=[["I couldn't find it."]])
    svc, app, _ = make(fake, FakeApp(results=[{"ok": True, "result": {"headlines": [{"title": "Other"}]}}]))
    await run(svc, "who won the super bowl")
    assert [r["tool"] for r in app.of("action.run")] == ["look_up"]


async def test_misheard_wake_word_is_not_a_request(make):
    fake = FakeOllama()
    svc, app, _ = make(fake)
    await run(svc, "Hey alright.", origin="wake")
    assert app.text() == "I'm here. What do you need?" and fake.chat_bodies() == []


async def test_brief(make):
    days = [{"date": "2026-12-16", "high": 47, "low": 33, "rain": 40, "sky": "cloudy"}]
    app = FakeApp(results=[
{"ok": True, "result": {"headlines": [{"title": "One thing happened"}, {"title": "Another did"}, {"title": "A third"}]}},
        {"ok": True, "result": {"now": {"temp": 38, "sky": "clear"}, "days": days}},
        {"ok": True, "result": {"events": [{"title": "Dentist", "start": "2026-12-16T15:30:00-05:00", "end": "2026-12-16T16:00:00-05:00"}]}},
        {"ok": True, "result": {"reminders": [{"title": "Call mom", "due": "2026-12-16T17:00:00-05:00"}]}},
        {"ok": True, "result": {"battery": 18, "charging": False, "plugged_in": False}}])
    fake = FakeOllama()
    svc, app, _ = make(fake, app)
    await run(svc, "Good morning, Orion")
    assert app.text() == ("Good afternoon. It's 2:30 PM. 38 degrees and clear. High of 47, low of 33, with a 40% chance of rain. "
                          "One thing today: Dentist at 3:30 PM. 1 reminder due: Call mom at 5 PM. Your battery's down to 18%. "
                          "In the news: One thing happened. Another did.")
    assert fake.chat_bodies() == [] and all(r["tier"] == "auto" for r in app.of("action.run"))
    assert svc._sessions.is_tainted(svc._sessions.current())


async def test_brief_leaves_out_what_fails(make):
    svc, app, _ = make(FakeOllama(), FakeApp(results=[{"ok": False, "error": "no internet"}] * 5))
    await run(svc, "brief me")
    assert app.text() == "Good afternoon. It's 2:30 PM."


async def test_remember(make):
    kept = []
    svc, app, _ = make(FakeOllama(replies=[["Okay."]]), remember=lambda t: kept.append(t) or True)
    await run(svc, "remember that I park on level 3")
    assert kept == ["I park on level 3"] and app.text() == "I'll remember that."
    await run(svc, "remember when we talked about boats")
    assert len(kept) == 1


async def test_personal_search_asks_first(make):
    svc, app, _ = make(FakeOllama(), private_terms=lambda: frozenset({"maya"}))
    await run(svc, "google Maya phone number")
    await run(svc, "google best tacos")
    assert [(r["tier"], r["reason"]) for r in app.of("action.run")] == [("confirm", "personal"), ("auto", "named")]


async def test_a_profile_detail_the_owner_did_not_say_asks_first(make):
    fake = FakeOllama(tool_replies=[[tc("look_up", query="Arsenal score")]], replies=[["They won."]])
    svc, app, _ = make(fake, known_terms=lambda: frozenset({"arsenal"}))
    await run(svc, "did my team win last night")
    assert [(r["tier"], r["reason"]) for r in app.of("action.run")] == [("confirm", "personal")]


def test_private_terms():
    facts = [{"category": "person", "text": "Maya Lind is the owner's sister"}, {"category": "identity", "text": "Works with Jonas in March"},
             {"category": "interest", "text": "Follows Arsenal"}]
    assert private_terms(facts) == {"maya", "lind", "jonas"}
    assert is_personal("call 555 123 4567", frozenset()) and is_personal("a@b.com", frozenset()) and not is_personal("iPhone 17 vs 16", frozenset())


@pytest.mark.parametrize("fact,name", [("Maya lives in the north", "maya"), ("José plays chess", "jose"), ("Jo works nights", "jo"),
                                       ("Friends with Zoë and O'Brien", "zoe"), ("Jose\u0301 cooks", "jose"), ("McKay is a cousin", "mckay")])
def test_names_the_old_rule_missed(fact, name):
    terms = private_terms([{"category": "person", "text": fact}])
    assert name in terms and is_personal(f"{name.title()} address", terms)


@pytest.mark.parametrize("fact,query", [("José plays chess", "Jose address"), ("Jose plays chess", "José address"), ("İpek is a friend", "ipek address"),
                                        ("Ipek is a friend", "İPEK address"), ("Jose\u0301 cooks", "JOSE address"), ("Weiß is a cousin", "WEISS address"),
                                        ("X\u0331imena cooks", "ximena address"), ("Łukasz cooks", "Lukasz address"), ("Oyvind cooks", "Øyvind address"),
                                        ("Işık cooks", "IŞIK address"), ("Işık cooks", "isik address"), ("Æsa cooks", "Aesa address")])
def test_a_name_matches_however_it_is_written(fact, query):
    assert is_personal(query, private_terms([{"category": "person", "text": fact}]))


W = {"now": {"temp": 38, "sky": "clear"}, "days": [
    {"date": f"2026-12-{22 + i}", "high": 50 + i, "low": 30 + i, "rain": [0, 60, 30, 0, 0, 0, 0][i], "sky": "cloudy"} for i in range(7)]}


@pytest.mark.parametrize("text,say", [
    ("what's the weather", "38 degrees and clear. High of 50, low of 30."),
    ("what's the weather tomorrow", "Tomorrow: cloudy, high of 51, low of 31, with a 60% chance of rain."),
    ("will it rain tomorrow", "Looks like it: 60% chance of rain tomorrow."),
    ("do I need an umbrella today", "Probably not: 0% chance of rain today."),
    ("weather on Friday", "Friday: cloudy, high of 53, low of 33."),
])
def test_weather_lines(text, say):
    assert reports.weather(W, text, NOW) == say


def test_headlines_are_never_cut_mid_word():
    said = reports.headlines({"headlines": [{"title": "word " * 60}]})
    assert len(said) < 165 and said.endswith("word.")


def test_event_lines():
    ev = [{"title": "Standup", "start": "2026-12-23T09:00:00-05:00", "end": "2026-12-23T09:15:00-05:00"},
          {"title": "Holiday", "start": "2026-12-23T00:00:00-05:00", "end": "2026-12-24T00:00:00-05:00"}]
    assert reports.events({"events": ev}, "tomorrow", NOW) == "2 things tomorrow: Standup at 9 AM and Holiday all day."
    assert reports.events({"events": []}, "Friday", NOW) == "Nothing on your calendar on Friday."
