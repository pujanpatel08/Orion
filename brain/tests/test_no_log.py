"""The app refuses an action it can't record. Whatever path the request took, the owner hears why."""
import pathlib

import pytest

from fakes import FakeOllama
from orion_brain.agent import NO_LOG, NO_LOG_REPLY, NO_LOG_REST_REPLY
from orion_brain.ollama import ToolCall
from test_agent import FakeApp, make, run  # noqa: F401
from test_people_and_screen import found

pytestmark = pytest.mark.anyio

REFUSED = {"ok": False, "error": NO_LOG}


def test_the_app_sends_the_same_text():
    swift = pathlib.Path(__file__).parents[2] / "app/Orion/Hands/Executor.swift"
    assert f'static let noLog = "{NO_LOG}"' in swift.read_text()


@pytest.mark.parametrize("said", ["set the volume to 30", "remind me to drink water every two hours", "pause the music in 20 minutes"])
async def test_a_command_run_by_rule_says_why(make, said):  # noqa: F811
    fake = FakeOllama()
    svc, app, _ = make(fake, FakeApp(results=[REFUSED]))
    await run(svc, said)
    assert len(app.of("action.run")) == 1
    assert app.text().endswith(NO_LOG_REPLY)
    assert app.text().count(NO_LOG_REPLY) == 1


async def test_a_text_says_why(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(), FakeApp(results=[found("Mom"), REFUSED]))
    await run(svc, "text Mom I'm on my way")
    assert [p["tool"] for p in app.of("action.run")] == ["find_contact", "send_message"]
    assert app.text() == f"I couldn't send that. {NO_LOG_REPLY}"


async def test_the_model_does_not_word_it_and_nothing_more_runs(make):  # noqa: F811
    calls = [ToolCall("set_volume", {"level": 30}), ToolCall("open_app", {"name": "Notes"})]
    fake = FakeOllama(tool_replies=[calls], replies=[["All done, volume's at 30."]])
    svc, app, conn = make(fake, FakeApp(results=[REFUSED]))
    await run(svc, "I want the volume at 30, and then open Notes for me")
    assert len(app.of("action.run")) == 1
    assert app.text() == NO_LOG_REPLY
    assert len(app.of("chat.done")) == 1 and not app.of("chat.error")
    assert not svc._sessions.is_tainted(svc._sessions.current())


async def test_what_did_run_is_still_told(make):  # noqa: F811
    calls = [ToolCall("set_volume", {"level": 30}), ToolCall("open_app", {"name": "Notes"})]
    fake = FakeOllama(tool_replies=[calls], replies=[["All done."]])
    svc, app, _ = make(fake, FakeApp(results=[{"ok": True, "result": {"level": 30}}, REFUSED]))
    await run(svc, "I want the volume at 30, and then open Notes for me")
    assert app.text() == f"I only got this far: set volume to 30. {NO_LOG_REST_REPLY}"


async def test_what_was_read_is_still_answered(make):  # noqa: F811
    calls = [ToolCall("mac_status", {}), ToolCall("set_volume", {"level": 30})]
    fake = FakeOllama(tool_replies=[calls, None], replies=[["Your battery is at 80 percent."]])
    svc, app, _ = make(fake, FakeApp(results=[{"ok": True, "result": {"battery": 80, "plugged_in": True}}, REFUSED]))
    await run(svc, "how is the Mac doing for battery and I want the volume at 30")
    assert [p["tool"] for p in app.of("action.run")] == ["mac_status", "set_volume"]
    assert app.text().endswith(f"Your battery is at 80 percent. {NO_LOG_REPLY}")


async def test_nothing_runs_after_the_refusal(make):  # noqa: F811
    calls = [ToolCall("mac_status", {}), ToolCall("set_volume", {"level": 30})]
    fake = FakeOllama(tool_replies=[calls, [ToolCall("open_app", {"name": "Notes"})]])
    svc, app, _ = make(fake, FakeApp(results=[{"ok": True, "result": {"battery": 80, "plugged_in": True}}, REFUSED]))
    await run(svc, "how is the Mac doing for battery and I want the volume at 30, then open Notes")
    assert [p["tool"] for p in app.of("action.run")] == ["mac_status", "set_volume"]
    assert app.text().endswith(NO_LOG_REPLY)
    assert len(app.of("chat.done")) == 1


async def test_a_half_done_command_says_the_rest(make):  # noqa: F811
    two = {"ok": True, "result": {"reminders": [{"id": "a", "text": "drink water", "minutes": 60}, {"id": "b", "text": "stretch", "minutes": 60}]}}
    svc, app, _ = make(FakeOllama(), FakeApp(results=[two, {"ok": True, "result": {}}, REFUSED]))
    await run(svc, "stop reminding me")
    assert app.text() == f"Okay, no more reminders: drink water. {NO_LOG_REST_REPLY}"


async def test_plain_chat_never_mentions_the_log(make):  # noqa: F811
    """When the log can't be opened at launch the app refuses reads too, even one a rule tried on a guess."""
    svc, app, _ = make(FakeOllama(replies=[["That sounds right to me."]]), FakeApp(results=[REFUSED] * 5))
    await run(svc, "in the morning, coffee tastes better")
    assert app.of("action.run")
    assert app.text() == "That sounds right to me."


async def test_other_failures_do_not_mention_the_log(make):  # noqa: F811
    svc, app, _ = make(FakeOllama(), FakeApp(results=[{"ok": False, "error": "failed"}]))
    await run(svc, "set the volume to 30")
    assert NO_LOG_REPLY not in app.text()
