"""Which replies may be spoken by an online voice (ElevenLabs): only ones Orion's own code writes, never the model's.
Owner's decision, 2026-12-29, after five rounds of gaps in a filter that compared the model's words with the saved facts."""
from __future__ import annotations

# The replies to these hold an app's name, a number or a fixed phrase. Searches and websites repeat what the owner is
# looking for, and news, reminders, timer names and the rest hold other people's words or the owner's, so they stay here.
_FIXED = frozenset({"open_app", "quit_app", "set_volume", "set_timer", "window", "mac_status", "mac_control"})


def is_fixed(tool: str, args: dict) -> bool:
    if tool == "media":  # what is playing is a title
        return args.get("action") in ("play", "pause", "next", "previous")
    if tool == "weather":  # without a place, the reply is about where the owner is
        return bool(args.get("place"))
    return tool in _FIXED
