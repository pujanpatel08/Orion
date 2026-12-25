import json

from orion_brain.tools.registry import REGISTRY, ollama_tools
from orion_brain.tools.summaries import summary


def test_twenty_seven_tools():
    assert len(REGISTRY) == 31


def test_ollama_tools_sorted_and_stable():
    a, b = ollama_tools(), ollama_tools()
    assert json.dumps(a) == json.dumps(b)
    names = [t["function"]["name"] for t in a]
    assert names == sorted(names) and len(names) == 28


def test_schemas_forbid_extra():
    for t in ollama_tools():
        assert t["function"]["parameters"]["additionalProperties"] is False, t["function"]["name"]
        assert t["type"] == "function"


def test_summaries_are_templates():
    from orion_brain.tools.registry import QuitApp, CreateReminder
    from datetime import datetime, timezone
    assert summary("quit_app", QuitApp(name="Xcode")) == "Quit Xcode"
    r = CreateReminder(title="Call the dentist", due=datetime(2026, 12, 22, 10, 0, tzinfo=timezone.utc))
    assert summary("create_reminder", r) == "Add reminder “Call the dentist”, due Tue 22 Dec 10:00"
