"""Follow-ups on a file search, and items for a named Reminders list."""
import pytest

from fakes import FakeOllama
from orion_brain.followup import follow_up, same_list
from orion_brain.router import wants_repeat
from test_agent import FakeApp, make, run, tc  # noqa: F401
from test_everyday import NOW, steps

pytestmark = pytest.mark.anyio
FILES = ["~/Documents/itinerary.pdf", "~/Documents/old itinerary.pdf", "~/Desktop/trip.pdf"]
FOUND = {"ok": True, "result": {"files": [{"name": p.split("/")[-1], "path": p} for p in FILES]}}


@pytest.mark.parametrize("text,tool,path", [
    ("open the first one", "open_file", FILES[0]), ("open it", "open_file", FILES[0]), ("pull up the second pdf", "open_file", FILES[1]),
    ("open the last one", "open_file", FILES[2]), ("open number two", "open_file", FILES[1]), ("open the fifth one", "open_file", None),
    ("show it in Finder", "reveal_file", FILES[0]), ("show me the third one in Finder", "reveal_file", FILES[2]), ("reveal that file in the finder", "reveal_file", FILES[0]),
])
def test_which_file(text, tool, path):
    f = follow_up(text, FILES)
    assert (f.tool, f.path) == (tool, path)
    assert follow_up(text, []) is None


@pytest.mark.parametrize("text", ["open Chrome", "open the first tab in Safari", "show me the weather", "open it and email it to Sam", "close it", "is it the first one"])
def test_other_requests_are_not_follow_ups(text):
    assert follow_up(text, FILES) is None


def searching(make, *results):
    fake = FakeOllama(tool_replies=[[tc("find_files", query="trip itinerary", kind="pdf")]], replies=[["I found three."], ["Sure."], ["Sure."]])
    return make(fake, FakeApp(results=[FOUND, *results]))


async def test_a_found_file_opens_after_a_card(make):
    svc, app, _ = searching(make, {"ok": True, "result": {}}, {"ok": False, "error": "declined"})
    await run(svc, "find the trip itinerary pdf")
    await run(svc, "Open the second one.")
    await run(svc, "show the first one in Finder")
    assert [(r["tool"], r["args"].get("path"), r["tier"]) for r in app.of("action.run")[1:]] == [
        ("open_file", FILES[1], "confirm"), ("reveal_file", FILES[0], "confirm")]  # a file's name is outside text: always ask
    assert "Opening old itinerary.pdf." in app.text() and app.text().endswith("Okay, I left it.")


async def test_asking_for_more_than_was_found(make):
    svc, app, _ = searching(make)
    await run(svc, "find the trip itinerary pdf")
    await run(svc, "open the fifth one")
    assert len(app.of("action.run")) == 1 and app.text().endswith("I only found 3 files.")


async def test_it_means_the_file_only_right_after_the_search(make):
    svc, app, _ = searching(make)
    await run(svc, "find the trip itinerary pdf")
    await run(svc, "mute")
    await run(svc, "open it")
    assert [r["tool"] for r in app.of("action.run")] == ["find_files", "set_volume"]


async def test_a_found_program_never_runs(make):
    bad = {"ok": True, "result": {"files": [{"name": "setup.command", "path": "~/Downloads/setup.command"}]}}
    fake = FakeOllama(tool_replies=[[tc("find_files", query="setup")]], replies=[["Found one."]])
    svc, app, _ = make(fake, FakeApp(results=[bad]))
    await run(svc, "find the setup file")
    await run(svc, "open it")
    assert [r["tool"] for r in app.of("action.run")] == ["find_files"]
    assert "I don't open that kind of file" in app.text()


def rem(title, **kw):
    return [("create_reminder", {"title": title, **kw})]


@pytest.mark.parametrize("text,expect", [
    ("add milk to my Errands list", rem("milk", list="Errands")),
    ("Hey Orion, put some eggs and bread on the grocery list please", rem("eggs and bread", list="grocery")),
    ("add call the bank to my to-do list", rem("call the bank")),
    ("add milk to my Errands list tomorrow at 9am", rem("milk", due="2026-12-23T09:00:00-05:00", list="Errands")),
    ("add milk to my Errands list and open Spotify", rem("milk", list="Errands") + [("open_app", {"name": "Spotify"})]),
    # for the model, or for nobody
    ("add this to my Errands list", []), ("add milk to the list", []), ("add milk to my shopping list in Notes", []),
    ("add this song to my workout playlist", []), ("add water the plants to my Errands list every three days", []),
])
def test_items_for_a_list(text, expect):
    assert steps(text) == expect


def test_a_repeating_item_is_refused():
    assert wants_repeat("add water the plants to my Errands list every three days", NOW)


def test_same_list():
    assert same_list("grocery", ["Groceries", "Work"]) == "Groceries"
    assert same_list("shopping", ["Shopping List"]) == "Shopping List"
    assert same_list("errands", ["Errand", "Errands list"]) is None  # two could be meant
    assert same_list("grocery", ["Work", 3]) is None


async def test_the_list_is_found_under_its_other_name(make):
    no = {"ok": False, "error": "no such list", "result": {"available": ["Groceries", "Work"]}}
    svc, app, _ = make(FakeOllama(), FakeApp(results=[no, {"ok": True, "result": {}}, no]))
    await run(svc, "add milk to my grocery list")
    assert [r["args"]["list"] for r in app.of("action.run")] == ["grocery", "Groceries"]
    assert app.text() == "Added to your grocery list: milk."
    await run(svc, "add milk to my camping list")
    assert app.text().endswith("You don't have a list called camping.") and len(app.of("action.run")) == 3
