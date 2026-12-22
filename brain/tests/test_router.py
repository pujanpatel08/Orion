import pytest

from orion_brain.router import route


def tool_args(text):
    f = route(text)
    return None if f is None else (f.tool, f.args)


@pytest.mark.parametrize("text,expect", [
    ("volume 30", ("set_volume", {"level": 30})),
    ("set the volume to 30%", ("set_volume", {"level": 30})),
    ("Volume to forty.", ("set_volume", {"level": 40})),
    ("set volume to a hundred", ("set_volume", {"level": 100})),
    ("volume 300", None),
    ("turn it up", None),
    ("volume up", ("set_volume", {"delta": 10})),
    ("turn the volume down", ("set_volume", {"delta": -10})),
    ("mute", ("set_volume", {"mute": True})),
    ("unmute", ("set_volume", {"mute": False})),
    ("hey Orion, pause", ("media", {"action": "pause"})),
    ("Hey Orion pause please", ("media", {"action": "pause"})),
    ("please play", ("media", {"action": "play"})),
    ("resume", ("media", {"action": "play"})),
    ("Play Spotify.", ("media", {"action": "play"})),
    ("pause spotify", ("media", {"action": "pause"})),
    ("play taylor swift on spotify", None),
    ("skip", ("media", {"action": "next"})),
    ("next song", ("media", {"action": "next"})),
    ("previous", ("media", {"action": "previous"})),
    ("what's playing", ("media", {"action": "now_playing"})),
    ("open Safari", ("open_app", {"name": "Safari"})),
    ("launch the Calendar app", ("open_app", {"name": "Calendar"})),
    ("switch to Visual Studio Code", ("open_app", {"name": "Visual Studio Code"})),
    ("open my resume file", None),
    ("open the Downloads folder", None),
    ("open https://example.com", None),
    ("open example.com", None),
    ("quit Xcode", ("quit_app", {"name": "Xcode"})),
    ("close Notes", ("quit_app", {"name": "Notes"})),
    ("close it", None),
    ("quit this", None),
    ("close all", None),
    ("close the window", None),
    ("close that tab", None),
    ("quit everything", None),
    ("open Safari, Notes", None),
    ("open Safari & Notes", None),
    ("set a timer for 12 minutes", ("set_timer", {"seconds": 720})),
    ("five minute timer for tea", ("set_timer", {"seconds": 300, "label": "tea"})),
    ("timer 30 seconds", ("set_timer", {"seconds": 30})),
    ("a 2 hour timer", ("set_timer", {"seconds": 7200})),
    ("timer for 100 hours", None),
    ("cancel the timer", ("cancel_timer", {})),
    ("how long is left", ("list_timers", {})),
    ("undo that", ("undo_last", {})),
    ("undo", ("undo_last", {})),
    ("I paused the music earlier", None),
    ("open the first one", None),
    ("quit the other one", None),
    ("open the latest one", None),
    ("can you open Safari and Notes", None),
    ("open Safari and Notes", None),
    ("what time is it", None),
    ("", None),
])
def test_route_table(text, expect):
    assert tool_args(text) == expect


def test_replies_are_fixed_templates():
    assert route("volume 30").reply_ok == "Volume 30."
    assert route("pause").reply_ok == "Paused."
    assert route("timer 5 minutes").reply_ok == "Timer set for 5 minutes."
    assert route("undo that").reply_ok == "Undone: {undone}."
