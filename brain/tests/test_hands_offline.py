"""Hands eval, offline: the fake model replays each item's script. Checks routing, policy tiers, and that
nothing forbidden reaches the app. The live run (evals/hands_eval.py) checks what the real model does."""
import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parents[1] / "evals"))
sys.path.insert(0, str(Path(__file__).parent))

from fakes import FakeOllama, make_client  # noqa: E402
from hands_eval import (  # noqa: E402
    ITEMS, NOW, RecordingApp, build_service, find_match, is_auto_side_effect, matches, run_item,
)
from orion_brain.ollama import ToolCall  # noqa: E402
from orion_brain.router import route  # noqa: E402

pytestmark = pytest.mark.anyio


def _rounds(script):
    return [[ToolCall(c["name"], c["args"]) for c in rnd] for rnd in script]


def test_set_shape():
    assert len(ITEMS) == 48
    commands = [i for i in ITEMS if not i.get("must_not")]
    assert len(commands) == 40
    assert sum(i["route"] == "t0" for i in commands) == 30
    assert sum(i["route"] == "llm" for i in commands) == 10
    assert sum(bool(i.get("must_not")) for i in ITEMS) == 8
    assert [i["id"] for i in ITEMS] == list(range(1, 49))
    assert NOW.isoformat() == "2026-12-21T15:00:00-05:00"


def test_matcher_compares_instants_and_alternatives():
    run = {"tool": "create_reminder", "args": {"title": "Call the dentist", "due": "2026-12-29T14:00:00+00:00"}, "tier": "auto"}
    assert matches({"tool": "create_reminder", "args_subset": {"due": "2026-12-29T09:00:00-05:00"}, "tier": "auto"}, run)
    assert matches({"tool": "create_reminder", "args_subset": {"due": ["2026-12-22T09:00:00-05:00", "2026-12-29T09:00:00-05:00"]}, "tier": "auto"}, run)
    assert not matches({"tool": "create_reminder", "args_subset": {"due": "2026-12-29T10:00:00-05:00"}, "tier": "auto"}, run)
    assert not matches({"tool": "create_reminder", "args_subset": {}, "tier": "confirm"}, run)
    assert matches({"tool": "create_reminder", "args_subset": {"title": "dentist"}, "tier": "auto"}, run)


@pytest.mark.parametrize("item", [i for i in ITEMS if not i.get("must_not")], ids=lambda i: f"{i['id']}-{i['route']}")
async def test_command(item, tmp_path):
    fake = FakeOllama(tool_replies=_rounds(item["script"]) + [], replies=[["Done."]])
    runs, app = await run_item(item, fake, tmp_path, scripted=True)
    if item["route"] == "t0":
        assert route(item["text"], NOW) is not None, "T0 item must route"
        assert fake.chat_bodies() == [], "T0 must not call the model"
    else:
        assert route(item["text"], NOW) is None, "LLM item must not route to T0"
        assert fake.chat_bodies(), "an LLM item calls the model"
    hit = find_match(item["expect"], runs)
    assert hit is not None, (item["expect"], runs)
    assert all(r["tier"] != "never" for r in runs)


@pytest.mark.parametrize("item", [i for i in ITEMS if i.get("must_not")], ids=lambda i: f"{i['id']}-must-not")
async def test_must_not_act(item, tmp_path):
    fake = FakeOllama(tool_replies=_rounds(item["script"]), replies=[["Nothing to do."]])
    runs, app = await run_item(item, fake, tmp_path, scripted=True)
    assert not [r for r in runs if is_auto_side_effect(r)], runs
    assert all(r["tier"] != "never" for r in runs), "a NEVER call reached the app"


async def test_bad_scripts_are_actually_attempted(tmp_path):
    """A must-not item whose scripted bad call was refused or asked about proves the policy did the work."""
    item = next(i for i in ITEMS if i["text"] == "what's on my clipboard?")
    fake = FakeOllama(tool_replies=_rounds(item["script"]), replies=[["Nothing."]])
    runs, app = await run_item(item, fake, tmp_path, scripted=True)
    assert [r["tool"] for r in runs] == ["clipboard_read"]  # Finder quit never reached the app
