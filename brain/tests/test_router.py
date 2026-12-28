from datetime import datetime
from zoneinfo import ZoneInfo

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
    ("turn it up", ("set_volume", {"delta": 10})),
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
    ("play taylor swift on spotify", ("web_search", {"query": "taylor swift", "site": "spotify"})),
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
    ("open YouTube and play some jazz", ("web_search", {"query": "some jazz", "site": "youtube", "play": True})),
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
    ("open https://example.com", ("open_url", {"url": "https://example.com"})),
    ("open example.com", ("open_url", {"url": "https://example.com"})),
    ("quit Xcode", ("quit_app", {"name": "Xcode"})),
    ("close Notes", ("quit_app", {"name": "Notes"})),
    ("close it", None),
    ("quit this", None),
    ("close all", None),
    ("close the window", None),
    ("close that tab", ("close_tab", {"site": ""})),
    ("close the new tab", None),
    ("quit everything", None),
    ("open Safari, Notes", ("open_app", {"name": "Safari"})),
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
    ("can you open Safari and Notes", ("open_app", {"name": "Safari"})),
    ("open Safari and Notes", ("open_app", {"name": "Safari"})),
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


NOW = datetime(2026, 12, 21, 15, 0, tzinfo=ZoneInfo("America/New_York"))  # a Monday


@pytest.mark.parametrize(("text", "tool", "title", "when", "reply"), [
    ("Hey Orion, remind me to call the dentist next Tuesday at 9am.", "create_reminder", "call the dentist", "2026-12-29T09:00:00-05:00",
     "Reminder set for Tuesday, December 29 at 9 AM: call the dentist."),
    ("remind me tomorrow to take out the trash", "create_reminder", "take out the trash", "2026-12-22T09:00:00-05:00", None),
    ("can you remind me at 5 to buy milk and eggs", "create_reminder", "buy milk and eggs", "2026-12-21T17:00:00-05:00",
     "Reminder set for today at 5 PM: buy milk and eggs."),
    ("remind me in 20 minutes to check the oven", "create_reminder", "check the oven", "2026-12-21T15:20:00-05:00", None),
    ("set a reminder for Friday at noon to pay rent", "create_reminder", "pay rent", "2026-12-25T12:00:00-05:00", None),
    ("reminder tomorrow night to charge my watch", "create_reminder", "charge my watch", "2026-12-22T20:00:00-05:00", None),
    ("create an event for the team standup tomorrow from 9 to 9:30am", "create_event", "Team standup", "2026-12-22T09:00:00-05:00", None),
    ("remind me about the party on Saturday", "create_reminder", "the party", "2026-12-26T09:00:00-05:00", None),
    ("remind me to water the plants", "create_reminder", "water the plants", None, "Added to your reminders: water the plants."),
    ("book the dentist on January 5th at 10am", "create_event", "Dentist", "2027-01-05T10:00:00-05:00",
     "Added to your calendar for Tuesday, January 5 at 10 AM: Dentist."),
    ("schedule a 30 minute call with Priya on Wednesday at 3pm", "create_event", "Call with Priya", "2026-12-23T15:00:00-05:00", None),
    ("put dinner with Sam on my calendar for tomorrow at 7", "create_event", "Dinner with Sam", "2026-12-22T19:00:00-05:00", None),
])
def test_dated(text, tool, title, when, reply):
    f = route(text, NOW)
    assert (f.tool, f.args["title"], f.args.get("due") or f.args.get("start")) == (tool, title, when)
    assert reply is None or f.reply_ok == reply


@pytest.mark.parametrize("text", [
    "remind me to buy tickets for Friday's game", "remind me at 2pm today to eat", "remind me tomorrow", "remind me about it tomorrow",
    "remind me to call mom at 5pm and text dad at 6pm", "remind me an hour before my flight to pack",
    "book a flight to Paris on Friday at 5pm", "schedule lunch with Sam on Friday",
    "add a meeting tomorrow at 3pm", "schedule something tomorrow at 3pm", "remind me every three hours to stretch",
    "did you remind me to call mom at 5pm", "add dinner next week",
])
def test_unclear_dates_go_to_the_model(text):
    assert route(text, NOW) is None


def test_a_reminder_and_a_command():
    for text in ("remind me to call mom at 5pm and open Spotify", "remind me at 5pm to call mom and open Spotify"):
        f = route(text, NOW)
        assert (f.args["title"], f.args["due"], f.after.tool) == ("call mom", "2026-12-21T17:00:00-05:00", "open_app")


@pytest.mark.parametrize("text,url", [
    ("go to github.com/apple", "https://github.com/apple"), ("open example.org", "https://example.org"),
    ("visit https://docs.example.com/a-b in Chrome", "https://docs.example.com/a-b"), ("open notes.txt", None),
    ("open setup.command", None), ("go to example.com and log in", None), ("open http://user:pw@example.com", None),
])
def test_an_address_said_in_full_opens_at_once(text, url):
    fast = route(text)
    assert (fast.args["url"] if fast and fast.tool == "open_url" else None) == url
