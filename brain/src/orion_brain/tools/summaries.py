from __future__ import annotations

from datetime import datetime
from pathlib import PurePosixPath
from urllib.parse import urlparse

from pydantic import BaseModel

from ..dates import say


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
        case "clipboard_read": return "Read the clipboard"
        case "clipboard_write": return "Copy text to the clipboard"
        case "list_reminders": return "List reminders"
        case "create_reminder":
            due = f", due {_when(g('due'))}" if g("due") else ""
            return f"Add reminder “{g('title')}”{due}"
        case "list_events": return f"List events {_when(g('start'))} to {_when(g('end'))}"
        case "create_event":
            return f"Add event “{g('title')}” at {_when(g('start'))}"
        case "undo_last": return "Undo the last action"
    return tool


def done_reply(tool: str, a: BaseModel, now: datetime) -> str | None:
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
        case "clipboard_write": return "Copied."
        case "create_reminder":
            return f"Reminder set for {say(g('due'), now)}: {g('title')}." if g("due") else f"Added to your reminders: {g('title')}."
        case "create_event": return f"Added to your calendar for {say(g('start'), now)}: {g('title')}."
    return None
