from __future__ import annotations

import functools
from dataclasses import dataclass
from datetime import datetime, timedelta
from enum import IntEnum
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class Tier(IntEnum):
    AUTO = 0
    CONFIRM = 1
    NEVER = 2


class _Args(BaseModel):
    model_config = ConfigDict(extra="forbid")

    def check_time(self, now: datetime) -> str | None:
        """Extra checks that need the current time. Returns an error text or None."""
        return None


_DAY = "(monday|tuesday|wednesday|thursday|friday|saturday|sunday)"
REPEAT = f"^(daily|weekdays|weekends|weekly|biweekly|monthly|yearly|{_DAY}(,{_DAY}){{0,6}})$"


def _aware(v: datetime | None) -> datetime | None:
    if v is not None and v.tzinfo is None:
        raise ValueError("datetime needs a UTC offset")
    return v


def _in_window(v: datetime | None, now: datetime) -> bool:
    return v is None or now - timedelta(days=1) <= v <= now + timedelta(days=730)


class OpenApp(_Args):
    name: str = Field(min_length=1, max_length=60)


class QuitApp(_Args):
    name: str = Field(min_length=1, max_length=60)


class OpenUrl(_Args):
    url: str = Field(min_length=1, max_length=2000)


class FindFiles(_Args):
    query: str = Field(default="", max_length=200)  # empty: by kind and age only ("PDFs from this week")
    kind: Literal["any", "pdf", "image", "document", "folder", "project", "app"] = "any"
    modified_within_days: int | None = Field(default=None, ge=1, le=3650)


class PathArg(_Args):
    path: str = Field(min_length=1, max_length=1024)


class SetVolume(_Args):
    level: int | None = Field(default=None, ge=0, le=100)
    mute: bool | None = None
    delta: int | None = Field(default=None, ge=-100, le=100)

    @model_validator(mode="after")
    def _one(self) -> "SetVolume":
        if sum(v is not None for v in (self.level, self.mute, self.delta)) != 1:
            raise ValueError("set exactly one of level, mute, delta")
        return self


class Media(_Args):
    action: Literal["play", "pause", "next", "previous", "now_playing"]


class CloseTab(_Args):
    site: str = Field(default="", max_length=60)
    browser: Literal["chrome", "safari"] | None = None


class Window(_Args):
    action: Literal["minimize", "minimize_all", "hide", "maximize", "fullscreen", "left", "right", "center"]
    app: str = Field(default="", max_length=60)


class WebSearch(_Args):
    query: str = Field(min_length=1, max_length=200)
    site: Literal["google", "youtube", "maps", "directions", "spotify", "amazon", "wikipedia", "reddit", "github"] = "google"
    play: bool = False


class LookUp(_Args):
    query: str = Field(default="", max_length=200)  # empty: the top headlines


class Weather(_Args):
    place: str = Field(default="", max_length=80)  # empty: where the Mac is


class MacStatus(_Args):
    pass


class MacControl(_Args):
    action: Literal["lock_screen", "sleep_display", "sleep_mac", "dark_mode", "light_mode", "screenshot", "brightness"]
    level: int | None = Field(default=None, ge=0, le=100)
    delta: int | None = Field(default=None, ge=-100, le=100)

    @model_validator(mode="after")
    def _brightness(self) -> "MacControl":
        given = sum(v is not None for v in (self.level, self.delta))
        if given != (1 if self.action == "brightness" else 0):
            raise ValueError("brightness takes exactly one of level and delta, the others take none")
        return self


class RunShortcut(_Args):
    name: str = Field(min_length=1, max_length=80)


class CreateNote(_Args):
    text: str = Field(min_length=1, max_length=4000)


class SetTimer(_Args):
    seconds: int = Field(ge=1, le=86400)
    label: str = Field(default="", max_length=60)


class CancelTimer(_Args):
    id: str | None = Field(default=None, max_length=64)


class ListTimers(_Args):
    pass


class RepeatReminder(_Args):
    text: str = Field(min_length=1, max_length=120)
    minutes: int = Field(ge=5, le=1440)
    start: int | None = Field(default=None, ge=0, le=1439)
    end: int | None = Field(default=None, ge=0, le=1439)
    weekdays: bool | None = None
    for_minutes: int | None = Field(default=None, ge=5, le=1440)


class ListRepeating(_Args):
    pass


class StopRepeating(_Args):
    id: str = Field(min_length=1, max_length=64)


class ScheduleCommand(_Args):
    command: str = Field(min_length=1, max_length=300)
    at: datetime
    repeat: str | None = Field(default=None, pattern=REPEAT, max_length=80)

    _tz = field_validator("at")(lambda cls, v: _aware(v))

    def check_time(self, now: datetime) -> str | None:
        return None if _in_window(self.at, now) else "at is out of range"


class ListScheduled(_Args):
    pass


class CancelScheduled(_Args):
    id: str = Field(min_length=1, max_length=64)


class SaveRoutine(_Args):
    name: str = Field(min_length=1, max_length=60)
    command: str = Field(min_length=1, max_length=300)


class ListRoutines(_Args):
    pass


class DeleteRoutine(_Args):
    id: str = Field(min_length=1, max_length=64)


class AppItems(_Args):
    kind: str = Field(min_length=1, max_length=40)
    app: str = Field(default="", max_length=60)  # empty: the app in front


class AppRead(_Args):
    app: str = Field(min_length=1, max_length=60)
    kind: str = Field(min_length=1, max_length=40)
    name: str = Field(min_length=1, max_length=200)


class AppObject(_Args):
    app: str = Field(min_length=1, max_length=60)
    command: Literal["show", "play", "duplicate", "delete"]
    kind: str = Field(min_length=1, max_length=40)
    name: str = Field(min_length=1, max_length=200)


class UiItems(_Args):
    app: str = Field(default="", max_length=60)
    kind: Literal["button", "field"]


class UiScroll(_Args):
    app: str = Field(default="", max_length=60)
    direction: Literal["up", "down", "top", "bottom"]


class UiClick(_Args):
    app: str = Field(min_length=1, max_length=60)
    window: str = Field(max_length=200)
    kind: Literal["button", "link", "checkbox", "option", "tab", "menu"]
    name: str = Field(min_length=1, max_length=150)


class UiType(_Args):
    app: str = Field(min_length=1, max_length=60)
    window: str = Field(max_length=200)
    name: str = Field(min_length=1, max_length=150)
    text: str = Field(min_length=1, max_length=2000)


class AppMenu(_Args):
    app: str = Field(min_length=1, max_length=60)
    item: str = Field(min_length=1, max_length=300)


class ClipboardRead(_Args):
    pass


class ClipboardWrite(_Args):
    text: str = Field(max_length=10000)


class ListReminders(_Args):
    list: str | None = Field(default=None, max_length=100)
    due_before: datetime | None = None

    _tz = field_validator("due_before")(lambda cls, v: _aware(v))


class CreateReminder(_Args):
    title: str = Field(min_length=1, max_length=200)
    due: datetime | None = None
    list: str | None = Field(default=None, max_length=100)
    repeat: str | None = Field(default=None, pattern=REPEAT, max_length=80)

    _tz = field_validator("due")(lambda cls, v: _aware(v))

    @model_validator(mode="after")
    def _first(self) -> "CreateReminder":
        if self.repeat and self.due is None:
            raise ValueError("repeat needs a due time")
        return self

    def check_time(self, now: datetime) -> str | None:
        return None if _in_window(self.due, now) else "due is out of range"


class FindContact(_Args):
    name: str = Field(min_length=1, max_length=80)


class SendMessage(_Args):
    to: str = Field(min_length=1, max_length=120)
    handle: str = Field(min_length=3, max_length=120)  # the phone number or email the app found for `to`
    text: str = Field(min_length=1, max_length=2000)


class SendEmail(_Args):
    to: str = Field(min_length=1, max_length=120)
    handle: str = Field(min_length=3, max_length=120)
    subject: str = Field(min_length=1, max_length=200)
    text: str = Field(min_length=1, max_length=4000)


class FindMail(_Args):
    name: str = Field(max_length=120)


class ReplyEmail(_Args):
    to: str = Field(min_length=1, max_length=120)
    handle: str = Field(min_length=3, max_length=120)
    id: str = Field(min_length=1, max_length=20)
    subject: str = Field(max_length=200)
    text: str = Field(min_length=1, max_length=4000)


class ListMail(_Args):
    pass


class ShowDashboard(_Args):
    pass


class StartCall(_Args):
    to: str = Field(min_length=1, max_length=120)
    handle: str = Field(min_length=3, max_length=120)
    video: bool = False


class ReadScreen(_Args):
    pass


class ListEvents(_Args):
    start: datetime
    end: datetime

    _tz = field_validator("start", "end")(lambda cls, v: _aware(v))

    @model_validator(mode="after")
    def _range(self) -> "ListEvents":
        if self.end <= self.start:
            raise ValueError("end must be after start")
        if self.end - self.start > timedelta(days=31):
            raise ValueError("range is at most 31 days")
        return self


class CreateEvent(_Args):
    title: str = Field(min_length=1, max_length=200)
    start: datetime
    end: datetime | None = None
    duration_minutes: int | None = Field(default=None, ge=5, le=1440)
    calendar: str | None = Field(default=None, max_length=100)
    location: str | None = Field(default=None, max_length=200)
    repeat: str | None = Field(default=None, pattern=REPEAT, max_length=80)

    _tz = field_validator("start", "end")(lambda cls, v: _aware(v))

    @model_validator(mode="after")
    def _end(self) -> "CreateEvent":
        if self.end is not None and self.end <= self.start:
            raise ValueError("end must be after start")
        return self

    def check_time(self, now: datetime) -> str | None:
        if not _in_window(self.start, now) or not _in_window(self.end, now):
            return "time is out of range"
        return None


class UndoLast(_Args):
    pass


@dataclass(frozen=True)
class ToolSpec:
    name: str
    description: str
    args: type[BaseModel]
    tier: Tier
    side_effect: bool
    taints: bool
    named_args: tuple[str, ...]
    verbs: tuple[str, ...]
    undoable: bool


def _t(name, description, args, side_effect, *, taints=False, named=(), verbs=(), undoable=False,
       tier=Tier.AUTO) -> ToolSpec:
    return ToolSpec(name, description, args, tier, side_effect, taints, named, verbs, undoable)


_SPECS = [
    _t("open_app", "Open an app or bring a running app to the front.", OpenApp, True,
       named=("name",), verbs=("open", "launch", "start", "switch", "go", "pull", "bring", "restore", "unminimize")),
    _t("quit_app", "Quit an app politely (it may ask to save).", QuitApp, True,
       named=("name",), verbs=("quit", "close", "exit")),
    _t("open_url", "Open an http or https URL in the default browser.", OpenUrl, True,
       named=("url",), verbs=("open", "go", "visit", "show", "pull", "launch", "load")),
    _t("close_tab", "Close one browser tab in Chrome or Safari. site: the site or page name, like youtube; empty for the tab in front.",
       CloseTab, True, named=("site",), verbs=("close", "shut", "rid")),
    _t("find_files", "Search for files by name, kind and age with Spotlight (top 10).", FindFiles, False,
       taints=True),
    _t("open_file", "Open a file under the home folder in its default app.", PathArg, True,
       named=("path",), verbs=("open", "show", "launch", "pull", "load", "go", "bring")),
    _t("reveal_file", "Show a file in Finder.", PathArg, True,
       named=("path",), verbs=("reveal", "show", "find", "open")),
    _t("set_volume", "Set the output volume (0-100), change it by a delta, or mute/unmute.", SetVolume, True,
       verbs=("volume", "louder", "quieter", "mute", "unmute", "up", "down", "turn", "lower", "raise", "loud", "quiet"),
       undoable=True),
    _t("media", "Control Spotify or Music playback: play, pause, next, previous, or now_playing (tells what song is playing right now).", Media, True,
       verbs=("play", "pause", "next", "skip", "previous", "resume", "unpause", "put")),
    _t("set_timer", "Start a timer for a number of seconds, with an optional label.", SetTimer, True,
       verbs=("timer", "countdown"), undoable=True),
    _t("list_timers", "List the running timers.", ListTimers, False),
    _t("cancel_timer", "Cancel a timer (the newest one if no id).", CancelTimer, True,
       verbs=("cancel", "stop", "clear", "kill", "delete")),
    _t("repeat_reminder", "Say something every so many minutes.", RepeatReminder, True,
       named=("text",), verbs=("remind", "reminder"), undoable=True),
    _t("list_repeating", "List what repeats every so many minutes.", ListRepeating, False),
    _t("stop_repeating", "Stop one of those.", StopRepeating, True,
       verbs=("stop", "quit", "cancel", "delete", "remove", "turn", "clear")),
    _t("schedule_command", "Run one of the owner's commands later.", ScheduleCommand, True, named=("command",), undoable=True),
    _t("list_scheduled", "List the commands waiting to run.", ListScheduled, False),
    _t("cancel_scheduled", "Drop a command waiting to run.", CancelScheduled, True,
       verbs=("cancel", "stop", "delete", "remove", "turn", "clear"), undoable=True),
    _t("save_routine", "Keep a phrase that stands for a command.", SaveRoutine, True, named=("name", "command"), undoable=True),
    _t("list_routines", "List the owner's routines.", ListRoutines, False),
    _t("delete_routine", "Forget a routine.", DeleteRoutine, True, verbs=("delete", "remove", "forget", "cancel"), undoable=True),
    _t("app_items", "List what an app holds: its notes, playlists, windows, tabs or menu commands.", AppItems, False, taints=True),
    _t("app_read", "Read one thing in an app by name, such as a note.", AppRead, False, taints=True),
    _t("ui_items", "The buttons or text fields in an app's front window.", UiItems, False, taints=True),
    _t("ui_scroll", "Scroll the front window.", UiScroll, False),
    _t("ui_click", "Click one button in an app's front window.", UiClick, True, tier=Tier.CONFIRM),
    _t("ui_type", "Type into one text field in an app's front window.", UiType, True, tier=Tier.CONFIRM),
    _t("app_object", "Show, play, duplicate or delete one thing in an app by name.", AppObject, True, tier=Tier.CONFIRM),
    _t("app_menu", "Choose one command from an app's menus.", AppMenu, True, tier=Tier.CONFIRM),
    _t("clipboard_read", "Read the clipboard as text.", ClipboardRead, False, taints=True),
    _t("clipboard_write", "Put text on the clipboard.", ClipboardWrite, True,
       verbs=("copy", "clipboard"), undoable=True),
    _t("list_reminders", "List open reminders, optionally one list or due before a time.", ListReminders, False,
       taints=True),
    _t("create_reminder", "Add a reminder with an optional due time and list.", CreateReminder, True,
       named=("title",), verbs=("remind", "reminder", "add", "create", "put", "set"), undoable=True),
    _t("list_events", "List calendar events in a date range (at most 31 days).", ListEvents, False, taints=True),
    _t("create_event", "Add a calendar event (no invitees).", CreateEvent, True,
       named=("title",), verbs=("add", "create", "schedule", "put", "book", "event", "meeting", "calendar"),
       undoable=True),
    _t("window", "Minimize, hide, maximize, make full screen or place an app's window; minimize_all clears the desktop. app: empty for the app in front.",
       Window, True, named=("app",),
       verbs=("minimize", "minimise", "hide", "maximize", "maximise", "fullscreen", "full", "left", "right", "center", "clear", "desktop", "side", "next", "way")),
    _t("web_search", "Open search results in the browser on a site. play: with youtube, play the top video.", WebSearch, True,
       verbs=("search", "find", "look", "google", "youtube", "play", "watch", "show", "pull", "put", "video", "direction", "navigate", "take", "get", "map")),
    _t("look_up", "Look up facts, people, news, scores or anything recent on the web and answer with it. query: empty for top headlines.",
       LookUp, True, taints=True),
    _t("weather", "Weather now and for the next 7 days. place: a city, empty for here.", Weather, True),
    _t("mac_status", "Battery, free disk space and how the Mac is doing.", MacStatus, False),
    _t("mac_control", "Lock the screen, sleep, dark or light mode, take a screenshot, or change screen brightness.", MacControl, True,
       verbs=("lock", "sleep", "dark", "mode", "screenshot", "brightness", "brighter", "dimmer", "dim", "screen", "display", "bright")),
    _t("run_shortcut", "Run one of the owner's Shortcuts by name.", RunShortcut, True,
       named=("name",), verbs=("run", "start", "shortcut", "trigger", "activate", "scene", "light")),
    _t("create_note", "Write a new note in the Notes app.", CreateNote, True,
       named=("text",), verbs=("note", "write", "jot")),
    _t("read_screen", "Read the text in the window in front, and what is selected in it: a page, email, document or error the owner means by \"this\".",
       ReadScreen, False, taints=True),
    _t("find_contact", "Look a person up in Contacts.", FindContact, False, taints=True),
    _t("send_message", "Send a text with Messages.", SendMessage, True, tier=Tier.CONFIRM),
    _t("send_email", "Send an email with Mail.", SendEmail, True, tier=Tier.CONFIRM),
    _t("find_mail", "Find the newest emails from someone.", FindMail, False, taints=True),
    _t("reply_email", "Reply to an email with Mail.", ReplyEmail, True, tier=Tier.CONFIRM),
    _t("list_mail", "Who the unread emails in Mail are from and their subjects.", ListMail, False, taints=True),
    _t("start_call", "Call someone.", StartCall, True, tier=Tier.CONFIRM),
    _t("show_dashboard", "Bring Obsidian to the front.", ShowDashboard, False),
    _t("undo_last", "Undo the newest undoable action of this session.", UndoLast, True,
       verbs=("undo",)),
]

REGISTRY: dict[str, ToolSpec] = {s.name: s for s in _SPECS}
# Started only by a rule on the owner's own sentence. The model never sees these and can't call them.
RULE_ONLY = frozenset({"find_contact", "send_message", "send_email", "start_call", "find_mail", "reply_email",
                       "repeat_reminder", "list_repeating", "stop_repeating",
                       "schedule_command", "list_scheduled", "cancel_scheduled", "save_routine", "list_routines", "delete_routine", "app_items", "app_read", "app_object", "app_menu",
                       "ui_items", "ui_scroll", "ui_click", "ui_type", "show_dashboard"})


@functools.cache
def ollama_tools() -> list[dict]:
    out = []
    for name in sorted(REGISTRY.keys() - RULE_ONLY):
        s = REGISTRY[name]
        schema = s.args.model_json_schema()
        schema.pop("title", None)
        out.append({"type": "function",
                    "function": {"name": name, "description": s.description, "parameters": schema}})
    return out
