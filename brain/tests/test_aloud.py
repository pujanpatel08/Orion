"""Only a reply that code cleared may be spoken by an online voice."""
import pytest
from fakes import FakeOllama
from test_agent import FakeApp, make, run, tc  # noqa: F401
from orion_brain.aloud import is_public, may_leave, owner_is_personal

pytestmark = pytest.mark.anyio
CARD = "- Has a sister named Marisol.\n- Is allergic to peanuts.\n- Rents a flat for 1450 a month.\n- Studies botany."


def cloud(app):
    return [bool(p.get("cloud_ok")) for p in app.of("chat.delta")]


@pytest.mark.parametrize("text", ["Marisol called.", "With your allergies, skip it.", "That's 1450 a month.", "Botanists love it.",
                                  "Write to a@b.co.", "Call 555 123 4567.",
                                  "That's $1,450.", "It comes to 1 450.", "Around fourteen fifty.", "One thousand four hundred and fifty.", "It's １４５０.", "$1,450.00 a month.", "Fourteen fifty, twelve months a year.",
                                  "14 hundred and fifty.", "14 fifty.", "1.45k a month.", "It's 1450-1500.", "Forty-five hundred.", "14\n50"])
def test_saved_facts_stay(text):
    assert not may_leave(text, CARD, frozenset({"marisol"}))


@pytest.mark.parametrize("text", ["Volume's at 40.", "It's 12 degrees in Oslo and raining.", "Honey never spoils.", "On it.", "Tuples are for fixed data."])
def test_plain_sentences_may_leave(text):
    assert may_leave(text, CARD, frozenset({"marisol"}))


@pytest.mark.parametrize("text", ["I'm pregnant", "my rent went up", "should I tell Marisol", "we broke up", "I’ve been sick", "she hates me", "can I drink on antibiotics",
                                  "how do I tell him it's over", "I want to quit drinking", "Dad is mad, talk to me", "is chemo right for me", "how do we split up"])
def test_owner_talking_about_life(text):
    assert owner_is_personal(text, frozenset({"marisol"}))


@pytest.mark.parametrize("text", ["tell me a joke", "turn down my music", "can you open Safari", "hey, can you tell me about Mars", "who won the cup"])
def test_owner_asking_plainly(text):
    assert not owner_is_personal(text, frozenset({"marisol"}))


@pytest.mark.parametrize("fact", ["- Pays $1,450.00.", "- Pays fourteen fifty.", "- Pays 14 hundred and fifty."])
def test_a_big_number_in_the_facts_keeps_big_numbers_here(fact):
    assert not may_leave("That's 1450.", fact, frozenset()) and may_leave("Volume's at 40.", fact, frozenset())


def test_small_numbers_are_compared_and_big_ones_are_free_without_saved_ones():
    assert not may_leave("She's seven.", "- Has a 7 year old.", frozenset())
    assert may_leave("Everest is 8,849 metres tall.", "- Has a 7 year old.", frozenset())


@pytest.mark.parametrize("a, b", [("37", "thirty-seven"), ("37", "thirty seven"), ("37th", "thirty-seventh"), ("14", "fourteenth"), ("30", "thirtieth"),
                                  ("7", "seven"), ("21", "twentyone")])
def test_a_small_number_is_the_same_said_or_written(a, b):
    assert not may_leave(f"It says {b}.", f"- Is {a}.", frozenset()) and not may_leave(f"It says {a}.", f"- Is {b}.", frozenset())
    assert may_leave("It says 38.", f"- Is {b}.", frozenset())


def test_numbers_from_two_facts_are_not_only_read_as_one():
    card = "- Is turning thirty.\n- Seven cats."
    assert not any(may_leave(f"It's {n}.", card, frozenset()) for n in ("30", "7", "thirty", "seven", "37"))


@pytest.mark.parametrize("tool, args, public", [
    ("media", {"action": "now_playing"}, False), ("media", {"action": "pause"}, True), ("cancel_timer", {}, False), ("list_timers", {}, False),
    ("weather", {"place": ""}, False), ("weather", {"place": "Oslo"}, True), ("web_search", {"site": "directions"}, False), ("web_search", {"site": "maps"}, False), ("web_search", {"site": "new"}, False),
    ("web_search", {"site": "youtube"}, True), ("find_mail", {}, False), ("made_up", {}, False)])
def test_which_tools_are_public(tool, args, public):
    assert is_public(tool, args) is public


async def test_what_is_playing_stays_here(make):  # noqa: F811
    app = FakeApp(results=[{"ok": True, "result": {"track": "Therapy Hour", "artist": "Some Show"}}])
    svc, app, _ = make(FakeOllama(), app)
    await run(svc, "what's playing")
    assert cloud(app) == [False]


async def test_plain_chat_and_commands_are_cleared(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(replies=[["Honey never spoils."]]))
    await run(svc, "tell me something odd")
    await run(svc, "set the volume to 40")
    await run(svc, "what's 15% of 80")
    assert cloud(app) == [True] * 3


async def test_a_saved_fact_keeps_the_rest_of_that_reply_here(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(replies=[["Try satay. ", "But peanuts are out. ", "Pick curry."], ["Honey never spoils."]]))
    svc._prefix.set_card(CARD)
    await run(svc, "name a good dinner")
    assert cloud(app) == [True, False, False]
    await run(svc, "tell me something odd")
    assert cloud(app)[-1] is True


async def test_private_reads_keep_the_whole_conversation_here(make):  # noqa: F811
    app = FakeApp(results=[{"ok": True, "result": {"events": [{"title": "Scan at the clinic", "start": "2026-12-16T21:00:00Z", "end": "2026-12-16T22:00:00Z"}]}}])
    svc, app, _ = make(FakeOllama(replies=[["That's the clinic one."]]), app)
    await run(svc, "what's on the calendar today")
    await run(svc, "which one is first")
    await run(svc, "set the volume to 40")
    got = cloud(app)
    assert got[-1] is True and not any(got[:-1]) and len(got) >= 3


async def test_model_picking_a_private_tool(make):  # noqa: F811
    app = FakeApp(results=[{"ok": True, "result": {"text": "door code 9911"}}])
    svc, app, _ = make(FakeOllama(tool_replies=[[tc("clipboard_read")]], replies=[["It's a door code."]]), app)
    await run(svc, "explain the clipboard")
    assert cloud(app) == [False] * len(cloud(app)) and cloud(app)


async def test_personal_message_and_what_follows(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(replies=[["Rough."], ["Rest."]]))
    await run(svc, "I've been feeling sick")
    await run(svc, "any ideas")
    assert cloud(app) == [False, False]


async def test_remember_and_local_weather(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(replies=[["Sure."]]), remember=lambda f: True)
    await run(svc, "remember that the gate code is 4471")
    await run(svc, "what was that again")
    assert cloud(app) == [False, False]


async def test_a_private_read_after_a_saved_fact_still_marks_the_conversation(make):  # noqa: F811
    from orion_brain.agent import _keep_here, _say
    from orion_brain.sessions import SessionStore

    class Ctx:
        cleared, private, rid, sid = True, False, "r", "s"
        private_terms = known_terms = frozenset()
        emitted: list[str] = []
        prefix = type("P", (), {"card": CARD})

    svc, app, conn = make(FakeOllama())
    ctx = Ctx()
    ctx.notify, ctx.sessions = app, SessionStore(conn, now=svc._now)
    ctx.sid = ctx.sessions.new()
    await _say(ctx, "Peanuts are out.")
    assert not ctx.sessions.is_private(ctx.sid)
    _keep_here(ctx)  # what a private tool call does
    assert ctx.sessions.is_private(ctx.sid)
