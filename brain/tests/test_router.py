import pytest

from orion_brain.router import confirmed, route
from orion_brain.sessions import Msg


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
    ("Hey Orion, unpause my music in Spotify.", ("media", {"action": "play"})),
    ("Hey Orion, quit quit Spotify.", ("quit_app", {"name": "Spotify"})),
    ("um, hey Orion, open Spotify", ("open_app", {"name": "Spotify"})),
    ("pause the music, Orion", ("media", {"action": "pause"})),
    ("go to google chrome", ("open_app", {"name": "google chrome"})),
    ("Hey Orion, close the YouTube tab you just opened.", ("close_tab", {"site": "YouTube"})),
    ("No, I want you to close the YouTube tab that you just opened on my Chrome.", ("close_tab", {"site": "YouTube", "browser": "chrome"})),
    ("close the New York Times tab", ("close_tab", {"site": "New York Times"})),
    ("close youtube", ("close_tab", {"site": "YouTube"})),
    ("Can you shut the YouTube tab for me?", ("close_tab", {"site": "YouTube"})),
    ("get rid of the youtube tab", ("close_tab", {"site": "YouTube"})),
    ("close this tab", ("close_tab", {"site": ""})),
    ("close the tab in Chrome", ("close_tab", {"site": "", "browser": "chrome"})),
    ("close the tab in Firefox", None),
    ("close chatgpt", ("quit_app", {"name": "chatgpt"})),
    ("close the last tab", None),
    ("close all YouTube tabs", None),
    ("close every youtube tab", None),
    ("close the tab you just opened", None),
    ("skip this song", ("media", {"action": "next"})),
    ("open a new tab", None),
    ("Pause my music.", ("media", {"action": "pause"})),
    ("can you open Google Chrome for me?", ("open_app", {"name": "Google Chrome"})),
    ("Can you quit Spotify on my Mac?", ("quit_app", {"name": "Spotify"})),
    ("could you please quit the Spotify app", ("quit_app", {"name": "Spotify"})),
    ("open YouTube", ("open_url", {"url": "https://www.youtube.com"})),
    ("go to youtube", ("open_url", {"url": "https://www.youtube.com"})),
    ("Open YouTube in a new tab on Chrome.", ("open_url", {"url": "https://www.youtube.com"})),
    ("go to my bank", None),
    ("open YouTube and play some jazz", None),
    ("can you open the file I saved", None),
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
    ("close that tab", ("close_tab", {"site": ""})),
    ("close the new tab", None),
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


def test_open_browser_then_site():
    f = route("Can you open Google Chrome for me and go to YouTube?")
    assert (f.tool, f.args) == ("open_app", {"name": "Google Chrome"})
    assert (f.after.tool, f.after.args) == ("open_url", {"url": "https://www.youtube.com"})


OFFER = "Spotify's paused. Want me to quit it?"
QUIT = "Can you quit Spotify on my Mac?"


@pytest.mark.parametrize("text,history,expect", [
    ("Yes.", [Msg("user", QUIT), Msg("assistant", OFFER)], "quit_app"),
    ("Yes, quit it.", [Msg("user", QUIT), Msg("assistant", OFFER), Msg("user", "Yes."), Msg("assistant", OFFER)], "quit_app"),
    ("yes, open it", [Msg("user", QUIT), Msg("assistant", OFFER)], None),  # not what was asked
    ("no", [Msg("user", QUIT), Msg("assistant", OFFER)], None),
    ("No, okay.", [Msg("user", QUIT), Msg("assistant", OFFER)], None),
    ("Yes.", [Msg("user", QUIT), Msg("assistant", "Quit Spotify.")], None),  # nothing was offered
    ("Yes.", [Msg("user", QUIT), Msg("assistant", "Want me to play jazz?"), Msg("user", "hm"), Msg("assistant", OFFER)], None),
    ("Yes.", [Msg("user", "how are you"), Msg("assistant", OFFER)], None),
    ("Yes.", [], None),
])
def test_yes_runs_the_owners_own_earlier_command(text, history, expect):
    got = confirmed(text, history)
    assert (got and got[0].tool) == expect
    if got:
        assert got[1] == QUIT  # the policy judges the owner's words, never the model's offer


def _steps(f):
    out = []
    while f:
        out.append((f.tool, *f.args.values()))
        f = f.after
    return out


YT = ("open_url", "https://www.youtube.com")


@pytest.mark.parametrize("text,steps", [
    ("Unpause Spotify and then go to Google Chrome, open a new tab and go to YouTube.",
     [("media", "play"), ("open_app", "Google Chrome"), YT]),
    ("Open a new tab in Google Chrome and go to YouTube.", [YT]),
    ("go to Google Chrome and in a new tab open YouTube", [("open_app", "Google Chrome"), YT]),
    ("pause the music and set the volume to 20", [("media", "pause"), ("set_volume", 20)]),
    ("open Spotify, then quit Safari", [("open_app", "Spotify"), ("quit_app", "Safari")]),
    ("open Safari and tell me a joke", []),  # one part for the model sends it all there
    ("open Safari and open a new tab", []),
    ("open Notes, Mail, Safari, Music, Calendar and Photos", []),
])
def test_several_commands_in_one_request(text, steps):
    assert _steps(route(text)) == steps
