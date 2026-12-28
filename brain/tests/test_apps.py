import pytest
from fakes import FakeOllama
from orion_brain import apps
from orion_brain.apps import Ask
from test_agent import FakeApp, make, run  # noqa: F401

pytestmark = pytest.mark.anyio
MENUS = ["File > New Window", "File > Export…", "File > Export as PDF…", "Edit > Find > Find…", "View > Zoom In", "Window > Zoom", "Window > New Window"]


@pytest.mark.parametrize("text,expect", [
    ("what playlists do I have in Music", Ask("playlist", "Music", sure=True)), ("how many notes are there in the Notes app", Ask("note", "Notes")),
    ("list my albums in Photos", Ask("album", "Photos", sure=True)), ("what tabs do I have open", Ask("tab", sure=True)), ("which windows are open in Microsoft Excel", Ask("window", "Microsoft Excel")),
    ("play my chill playlist in Music", Ask("playlist", "Music", "play", "chill")), ("show me the groceries note in Notes", Ask("note", "Notes", "show", "groceries")),
    ("delete the note called old plan in Notes", Ask("note", "Notes", "delete", "old plan")),
    ("in Preview, click export as PDF", Ask("menu item", "Preview", "menu", "export as PDF")),
    ("choose zoom from the window menu in Preview", Ask("menu item", "Preview", "menu", "zoom", "window")),
    ("click zoom in in Preview", Ask("menu item", "Preview", "menu", "zoom in")),
    ("choose New Window from the File menu", Ask("menu item", "", "menu", "New Window", "File")),
])
def test_what_is_asked(text, expect):
    assert apps.ask(text) == expect


@pytest.mark.parametrize("text", ["open Spotify", "play some jazz", "what notes should I take", "what's on my calendar", "what reminders do I have", "show me the weather",
                                  "delete it", "open a new note in Notes", "what projects do I have", "play the next song"])
def test_not_for_an_app(text):
    assert apps.ask(text) is None


def test_a_loose_one_is_only_a_maybe():
    assert apps.ask("in Preview, export as PDF") is None
    assert apps.maybe("in Preview, export as PDF") == Ask("menu item", "Preview", "menu", "export as PDF", loose=True)


def test_menu_commands_match_the_whole_command():
    def p(name, menu="", loose=False):
        return apps.pick(Ask("menu item", "X", "menu", name, menu, loose), MENUS)
    assert p("export as pdf") == ["File > Export as PDF…"] and p("export") == ["File > Export…"]
    assert p("a new window") == ["File > New Window", "Window > New Window"] and p("new window", "File") == ["File > New Window"]
    assert p("find") == ["Edit > Find > Find…"] and p("the weather", loose=True) == [] and p("expor as pdf", loose=True) == []


def items(app, *names):
    return {"ok": True, "result": {"app": app, "names": list(names), "total": len(names)}}


OK = {"ok": True, "result": {"done": True}}


async def go(make, text, *results):
    fake = FakeOllama()
    svc, app, _ = make(fake, FakeApp(results=list(results)))
    await run(svc, text)
    return [(r["tool"], r["tier"], r["args"]) for r in app.of("action.run")], app.text(), fake.chat_bodies()


async def test_a_list_is_read_without_the_model(make):
    runs, said, chats = await go(make, "what playlists do I have in Music?", items("Music", "Chill Vibes", "Gym"))
    assert [r[:2] for r in runs] == [("app_items", "auto")] and said == "2 playlists in Music: Chill Vibes and Gym." and not chats


async def test_the_card_shows_the_real_name(make):
    runs, said, _ = await go(make, "play my chill playlist in Music", items("Music", "Chill Vibes", "Gym"), OK)
    assert runs[1] == ("app_object", "confirm", {"app": "Music", "command": "play", "kind": "playlist", "name": "Chill Vibes"}) and said == "Done."


async def test_a_menu_command_asks_with_its_whole_path(make):
    runs, _, _ = await go(make, "In Preview, export as PDF.", items("Preview", *MENUS), OK)
    assert runs[1] == ("app_menu", "confirm", {"app": "Preview", "item": "File > Export as PDF…"})


async def test_two_alike_are_named_and_nothing_runs(make):
    runs, said, _ = await go(make, "click new window in Preview", items("Preview", *MENUS))
    assert len(runs) == 1 and "File > New Window and Window > New Window" in said


async def test_saying_no_and_no_permission(make):
    _, said, _ = await go(make, "in Preview, click zoom in", items("Preview", *MENUS), {"ok": False, "error": "declined"})
    assert said == "Okay, I left it."
    hint = "Orion needs permission to use other apps' menus and windows. Allow it in Privacy & Security → System & App Protection Override."
    runs, said, _ = await go(make, "in Preview, click zoom in", {"ok": False, "error": hint})
    assert said.endswith(hint) and len(runs) == 1


async def test_what_names_no_app_goes_on_to_the_model(make):
    for text, first in (("in the morning, what should I eat", {"ok": False, "error": "no such app"}), ("in Preview, what does zoom do", items("Preview", *MENUS))):
        runs, _, chats = await go(make, text, first)
        assert len(runs) <= 1 and chats


async def test_private_apps_are_left_alone(make):
    runs, said, _ = await go(make, "in 1Password, click copy password")
    assert runs == [] and said == "I stay out of 1Password."


async def test_an_unknown_app_is_said_plainly(make):
    runs, said, chats = await go(make, "what notes do I have in Nosuch", {"ok": False, "error": "no such app", "result": {"closest": ["Notes"]}})
    assert said == "I can't find an app called Nosuch." and len(runs) == 1 and not chats


async def test_the_browser_named_first(make):
    runs, _, chats = await go(make, "In Chrome, open youtube.com", {"ok": True, "result": {"opened": "youtube.com"}})
    assert [(t, a) for t, _, a in runs] == [("open_url", {"url": "https://youtube.com"})] and not chats


async def test_two_with_the_same_name_are_left_alone(make):
    runs, said, _ = await go(make, "delete the untitled note in Notes", items("Notes", "Untitled", "Plan", "Untitled"))
    assert len(runs) == 1 and said == "More than one note in Notes has that name, so I left them alone."
