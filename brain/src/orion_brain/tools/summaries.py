from __future__ import annotations

from datetime import datetime
from pathlib import PurePosixPath
from urllib.parse import urlparse

from pydantic import BaseModel

from ..dates import every, say


SITE_NAMES = {"google": "Google", "youtube": "YouTube", "maps": "Google Maps", "directions": "Google Maps", "spotify": "Spotify",
              "amazon": "Amazon", "wikipedia": "Wikipedia", "reddit": "Reddit", "github": "GitHub"}


MAC_REPLIES = {"lock_screen": "Locked.", "sleep_display": "Screen's off.", "sleep_mac": "Good night.", "dark_mode": "Dark mode's on.",
               "light_mode": "Light mode's on.", "screenshot": "Got it. It's on your desktop.", "brightness": "Brightness changed."}


def window_reply(action: str, app: str, result: object = None) -> str:
    """Says what really happened: an app Orion could only hide was not minimized."""
    name = app or "That window"
    if isinstance(result, dict) and result.get("hidden"):
        return f"I hid {app or 'it'}."
    return {"minimize": f"{name} is minimized.", "minimize_all": "Desktop's clear.", "hide": f"{name} is hidden.",
            "maximize": f"{name} fills the screen.", "fullscreen": f"{name} is full screen.", "left": f"{name} is on the left.",
            "right": f"{name} is on the right.", "center": f"{name} is centered."}[action]


def search_reply(site: str, query: str, play: bool, result: object = None) -> str:
    if site == "directions":
        return f"Here's the way to {query}."
    if play and isinstance(result, dict) and result.get("opened") == "video":
        return f"Playing the top video for {query}."
    if site == "spotify":
        return f"Here's {query} in Spotify. Press play on the one you want."
    return f"Here's {query} on {SITE_NAMES[site]}."


def _when(d: datetime) -> str:
    return d.strftime("%a %-d %b %H:%M")


def _dur(seconds: int) -> str:
    if seconds % 3600 == 0:
        n, u = seconds // 3600, "hour"
    elif seconds % 60 == 0:
        n, u = seconds // 60, "minute"
    else:
        n, u = seconds, "second"
    return f"{n} {u}{'' if n == 1 else 's'}"


def summary(tool: str, a: BaseModel) -> str:
    """Fixed templates only. Never model prose."""
    g = lambda k: getattr(a, k, None)  # noqa: E731
    match tool:
        case "open_app": return f"Open {g('name')}"
        case "quit_app": return f"Quit {g('name')}"
        case "close_tab": return f"Close the {g('site')} tab" if g("site") else "Close the tab in front"
        case "open_url": return f"Open {g('url')}"
        case "find_files":
            if g("kind") == "project":
                return "Look through your projects"
            return f"Search files for “{g('query')}”"
        case "open_file": return f"Open {g('path')}"
        case "reveal_file": return f"Show {g('path')} in Finder"
        case "set_volume":
            if g("mute") is not None:
                return "Mute" if g("mute") else "Unmute"
            if g("level") is not None:
                return f"Set volume to {g('level')}"
            d = g("delta")
            return f"Turn volume {'up' if d > 0 else 'down'} by {abs(d)}"
        case "media":
            return {"play": "Play", "pause": "Pause", "next": "Next track", "previous": "Previous track",
                    "now_playing": "Check what is playing"}[g("action")]
        case "set_timer":
            lab = f" for “{g('label')}”" if g("label") else ""
            return f"Start a {_dur(g('seconds'))} timer{lab}"
        case "list_timers": return "List timers"
        case "cancel_timer": return "Cancel the timer"
        case "app_items": return f"Look at the {g('kind')}s in {g('app') or 'the app in front'}"
        case "app_read": return f"Read the {g('kind')} \"{g('name')}\" in {g('app')}"
        case "ui_items": return f"Look at the {g('kind')}s in {g('app') or 'the app in front'}"
        case "ui_scroll": return f"Scroll {'to the ' if g('direction') in ('top', 'bottom') else ''}{g('direction')}"
        case "ui_click": return f"In {g('app')}, click {g('name')}"
        case "ui_type": return f"In {g('app')}, type “{g('text')}”"
        case "app_object": return f"{g('command').capitalize()} the {g('kind')} \"{g('name')}\" in {g('app')}"
        case "app_menu": return f"In {g('app')}, choose {g('item')}"
        case "repeat_reminder": return f"Remind you every {_dur(g('minutes') * 60)}: {g('text')}"
        case "list_repeating": return "List your repeating reminders"
        case "stop_repeating": return "Stop a repeating reminder"
        case "schedule_command": return f"Run “{g('command')}” {every(g('repeat'), g('at')) if g('repeat') else _when(g('at'))}"
        case "list_scheduled": return "List your scheduled commands"
        case "cancel_scheduled": return "Cancel a scheduled command"
        case "save_routine": return f"Save “{g('name')}” as: {g('command')}"
        case "list_routines": return "List your routines"
        case "delete_routine": return "Forget a routine"
        case "clipboard_read": return "Read the clipboard"
        case "clipboard_write": return "Copy text to the clipboard"
        case "list_reminders": return "List reminders"
        case "create_reminder":
            due = f", {every(g('repeat'), g('due'))}" if g("repeat") else f", due {_when(g('due'))}" if g("due") else ""
            return f"Add reminder “{g('title')}”{due}"
        case "list_events": return f"List events {_when(g('start'))} to {_when(g('end'))}"
        case "create_event":
            return f"Add event “{g('title')}” {every(g('repeat'), g('start')) if g('repeat') else 'at ' + _when(g('start'))}"
        case "window":
            app = g("app") or "this window"
            return {"minimize": f"Minimize {app}", "minimize_all": "Clear the desktop", "hide": f"Hide {app}",
                    "maximize": f"Maximize {app}", "fullscreen": f"Make {app} full screen", "left": f"Move {app} to the left half",
                    "right": f"Move {app} to the right half", "center": f"Center {app}"}[g("action")]
        case "web_search":
            if g("site") == "directions":
                return f"Get directions to “{g('query')}”"
            return f"{'Play the top video for' if g('play') else 'Search'} “{g('query')}” on {SITE_NAMES[g('site')]}"
        case "look_up": return f"Look up “{g('query')}” on the web" if g("query") else "Get the top headlines"
        case "weather": return f"Check the weather in {g('place')}" if g("place") else "Check the weather"
        case "mac_status": return "Check the Mac"
        case "mac_control":
            if g("action") == "brightness":
                return f"Set brightness to {g('level')}" if g("level") is not None else f"Turn brightness {'up' if g('delta') > 0 else 'down'}"
            return {"lock_screen": "Lock the screen", "sleep_display": "Turn off the screen", "sleep_mac": "Put the Mac to sleep",
                    "dark_mode": "Switch to dark mode", "light_mode": "Switch to light mode", "screenshot": "Take a screenshot"}[g("action")]
        case "run_shortcut": return f"Run the shortcut “{g('name')}”"
        case "create_note": return f"Write a note: “{g('text')[:80]}”"
        case "read_screen": return "Read the window in front"
        case "find_contact": return f"Look up {g('name')} in Contacts"
        case "send_message": return f"Text {g('to')}: “{g('text')}”"
        case "send_email": return f"Email {g('to')}: “{g('text')}”"
        case "find_mail": return f"Look for email from {g('name')}" if g("name") else "Look at the newest email"
        case "reply_email": return f"Reply to {g('to')}, at {g('handle')}: “{g('text')}”"
        case "list_mail": return "Check for new email"
        case "start_call": return f"{'FaceTime' if g('video') else 'Call'} {g('to')}"
        case "show_dashboard": return "Bring Obsidian to the front"
        case "undo_last": return "Undo the last action"
    return tool


def done_reply(tool: str, a: BaseModel, now: datetime, result: object = None) -> str | None:
    """What Orion says after an action that worked. None: the model must answer (reads, lists)."""
    g = lambda k: getattr(a, k, None)  # noqa: E731
    match tool:
        case "open_app": return f"Opened {g('name')}."
        case "quit_app": return f"Closed {g('name')}."
        case "close_tab": return f"Closed the {g('site')} tab." if g("site") else "Closed that tab."
        case "open_url": return f"Opened {(urlparse(g('url').strip()).hostname or 'the page').removeprefix('www.')}."
        case "open_file": return f"Opened {PurePosixPath(g('path')).name}."
        case "reveal_file": return "It's showing in Finder."
        case "set_volume":
            if g("mute") is not None:
                return "Muted." if g("mute") else "Unmuted."
            return f"Volume {g('level')}." if g("level") is not None else "Volume changed."
        case "media":
            return {"play": "Playing.", "pause": "Paused.", "next": "Next.", "previous": "Previous."}.get(g("action"))
        case "set_timer": return f"Timer set for {_dur(g('seconds'))}."
        case "cancel_timer": return "Timer cancelled."
        case "window": return window_reply(g("action"), g("app"), result)
        case "web_search": return search_reply(g("site"), g("query"), g("play"), result)
        case "mac_control": return MAC_REPLIES.get(g("action"))
        case "run_shortcut": return f"Ran {g('name')}."
        case "create_note": return "Noted."
        case "clipboard_write": return "Copied."
        case "create_reminder":
            if g("repeat"):
                return f"Reminder set {every(g('repeat'), g('due').astimezone(now.tzinfo))}: {g('title')}."
            return f"Reminder set for {say(g('due'), now)}: {g('title')}." if g("due") else f"Added to your reminders: {g('title')}."
        case "create_event" if g("repeat"): return f"Added to your calendar {every(g('repeat'), g('start').astimezone(now.tzinfo))}: {g('title')}."
        case "create_event": return f"Added to your calendar for {say(g('start'), now)}: {g('title')}."
    return None
