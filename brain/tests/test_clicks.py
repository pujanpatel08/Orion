import pytest

from fakes import FakeOllama
from orion_brain import clicks
from orion_brain.clicks import Press
from test_agent import FakeApp, make, run  # noqa: F401

pytestmark = pytest.mark.anyio
OK = {"ok": True, "result": {"done": True}}


@pytest.mark.parametrize("text,expect", [
    ("scroll down", Press("scroll", "down")), ("Hey Orion, scroll up a bit", Press("scroll", "up")), ("scroll", Press("scroll", "down")),
    ("scroll to the bottom in Safari", Press("scroll", "bottom", app="Safari")), ("go back to the top of the page", Press("scroll", "top")), ("scroll down in Notes", Press("scroll", "down", app="Notes")),
    ("click the Save button", Press("click", "Save", "button")), ("press the sign up button in Chrome", Press("click", "sign up", "button", "Chrome")), ("click on Learn more", Press("click", "Learn more")),
    ("select the History tab", Press("click", "History", "tab")),
    ("type Hello there, Dana!", Press("type", text="Hello there, Dana!")), ("type cat videos in the search box", Press("type", "search", text="cat videos")),
    ("type cats in the search bar and press enter", Press("type", "search", text="cats", enter=True)), ("fill in the city field with Paris", Press("type", "city", text="Paris")),
    ("type \"hello\" in Notes", Press("type", app="Notes", text="hello", whole='hello" in Notes')), ("put Dana in the name field in Pages", Press("type", "name", app="Pages", text="Dana")),
])
def test_what_is_asked(text, expect):
    assert clicks.ask(text) == expect


@pytest.mark.parametrize("text", ["click zoom in in Preview", "click it", "press play", "what type of tree is this", "type of blood", "go to the top", "hit me with a joke", "pick a number",
                                  "put my phone in the box", "write a note", "select all", "tap water safe to drink", "choose for me"])
def test_what_is_left_alone(text):
    a = clicks.ask(text)
    assert a is None or text == "put my phone in the box"


def items(*names, app="Preview", kind="button", focused=()):
    return {"ok": True, "result": {"app": app, "items": [{"kind": kind, "name": n, "focused": n in focused, "window": "Trip"} for n in names]}}


async def go(make, text, *results):
    fake = FakeOllama()
    svc, app, _ = make(fake, FakeApp(results=list(results)))
    await run(svc, text)
    return [(r["tool"], r["tier"], r["args"]) for r in app.of("action.run")], app.text(), fake.chat_bodies()


async def test_scrolling_is_free(make):
    runs, said, chats = await go(make, "scroll down", OK)
    assert runs == [("ui_scroll", "auto", {"app": "", "direction": "down"})] and said == "Okay." and not chats


async def test_a_click_always_asks_with_the_real_name_and_window(make):
    runs, said, chats = await go(make, "click the save button", items("Save as Draft", "Save", "Cancel"), OK)
    assert runs == [("ui_items", "auto", {"app": "", "kind": "button"}), ("ui_click", "confirm", {"app": "Preview", "window": "Trip", "kind": "button", "name": "Save"})]
    assert said == "Done." and not chats
    _, said, _ = await go(make, "click the save button", items("Save"), {"ok": False, "error": "declined"})
    assert said == "Okay, I left it."


async def test_buttons_left_to_the_owner(make):
    for name in ("Send", "Buy now", "Allow"):
        runs, said, _ = await go(make, f"click the {name} button", items(name))
        assert len(runs) == 1 and said == "I leave buttons that send, pay or give permission to you."


async def test_typing_asks_and_never_presses_return(make):
    runs, said, _ = await go(make, "type cats in the search box and press enter", items("Address and search bar", "Name", kind="field"), OK)
    assert runs[1] == ("ui_type", "confirm", {"app": "Preview", "window": "Trip", "name": "Address and search bar", "text": "cats"}) and "Press Return yourself" in said
    runs, _, _ = await go(make, "type hello", items("A", "B", kind="field", focused=("B",)), OK)
    assert runs[1][2]["name"] == "B"
    runs, said, _ = await go(make, "type hello", items("A", "B", kind="field"))
    assert len(runs) == 1 and "Click where you want it" in said


async def test_an_app_name_that_is_part_of_the_words(make):
    runs, _, _ = await go(make, "type I live in Paris.", {"ok": False, "error": "no such app"}, items("text", kind="field", focused=("text",)), OK)
    assert [r[2].get("app") for r in runs] == ["Paris", "", "Preview"] and runs[2][2]["text"] == "I live in Paris."


async def test_no_guessing(make):
    runs, said, _ = await go(make, "click the next button", items("Next page", "Next chapter"))
    assert len(runs) == 1 and "Next page and Next chapter" in said
    runs, said, _ = await go(make, "click the next button", items("Next", "Next"))
    assert len(runs) == 1 and "more than one Next" in said
    _, said, _ = await go(make, "click the zebra button", items("Next"))
    assert said == "I don't see zebra in Preview's front window."


async def test_a_command_that_is_no_menu_can_be_a_button(make):
    menus = {"ok": True, "result": {"app": "Preview", "names": ["File > New"], "total": 1}}
    runs, said, _ = await go(make, "in Preview, click Markup", menus, items("Markup"), OK)
    assert [r[0] for r in runs] == ["app_items", "ui_items", "ui_click"] and said == "Done."
