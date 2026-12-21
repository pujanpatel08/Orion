from __future__ import annotations

import os
import re
from dataclasses import dataclass
from datetime import datetime
from pathlib import PurePosixPath
from typing import Literal
from urllib.parse import urlparse

from pydantic import BaseModel, ValidationError

from ..persona.checks import normalize
from .registry import REGISTRY, Tier, ToolSpec

Reason = Literal["ok", "named", "not_named", "tainted", "never", "invalid"]

EXEC_SUFFIXES = {".app", ".command", ".sh", ".tool", ".pkg", ".dmg", ".workflow", ".scpt", ".terminal",
                 ".webloc", ".jar", ".py", ".fileloc", ".inetloc", ".mpkg", ".mobileconfig", ".prefpane"}
PROTECTED_APPS = {"orion", "finder", "loginwindow", "dock", "systemuiserver", "system ui server"}
STOPWORDS = {"a", "an", "the", "to", "me", "my", "for", "of", "on", "at", "in", "and", "please", "can", "you",
             "could", "would", "i", "it", "that", "this", "some", "up", "app"}


@dataclass(frozen=True)
class Decision:
    tier: Tier
    reason: Reason
    args: BaseModel | None = None
    error: str | None = None


def _fold(word: str) -> str:
    if len(word) > 3 and word.endswith("s") and not word.endswith("ss"):
        return word[:-1]
    return word


def _words(text: str) -> list[str]:
    s = normalize(text).lower().replace("'s", "").replace("'", "")
    return [_fold(w) for w in re.findall(r"[a-z0-9]+", s)]


def _home() -> str:
    return os.path.normpath(os.path.expanduser("~"))


def _norm_path(p: str) -> str:
    return os.path.normpath(os.path.expanduser(p))


def _under_home(p: str) -> bool:
    n = _norm_path(p)
    h = _home()
    return os.path.isabs(n) and (n == h or n.startswith(h + os.sep))


def _never(tool: str, args: BaseModel) -> str | None:
    if tool == "open_url":
        scheme = urlparse(args.url.strip()).scheme.lower()  # type: ignore[attr-defined]
        if scheme not in ("http", "https"):
            return "url scheme not allowed"
    elif tool in ("open_file", "reveal_file"):
        path = args.path  # type: ignore[attr-defined]
        if not _under_home(path):
            return "path outside the home folder"
        if tool == "open_file":
            parts = PurePosixPath(_norm_path(path)).parts
            if any(PurePosixPath(x).suffix.lower() in EXEC_SUFFIXES for x in parts):
                return "executable file"
    elif tool == "quit_app":
        n = normalize(args.name).strip().lower()  # type: ignore[attr-defined]
        n = n[:-4] if n.endswith(".app") else n
        if n in PROTECTED_APPS:
            return "protected app"
    return None


def named(spec: ToolSpec, args: BaseModel, owner_text: str) -> bool:
    owner = set(_words(owner_text))
    if spec.verbs and not any(_fold(v) in owner for v in spec.verbs):
        return False
    for field in spec.named_args:
        value = getattr(args, field, None)
        if not value:
            continue
        if field == "url":
            host = (urlparse(value.strip()).hostname or "").lower()
            host = host[4:] if host.startswith("www.") else host
            label = host.split(".")[0] if host else ""
            ot = normalize(owner_text).lower()
            if not host or not (host in ot or (label and label in owner)):
                return False
            continue
        if field == "path":
            value = PurePosixPath(value).stem
        need = [w for w in _words(value) if w not in STOPWORDS]
        if not all(w in owner for w in need):
            return False
    return True


def decide(tool: str, raw_args: dict, owner_text: str, tainted: bool, now: datetime) -> Decision:
    if now.tzinfo is None:
        now = now.astimezone()  # a naive clock is local time; comparing it with aware args would raise
    spec = REGISTRY.get(tool)
    if spec is None:
        return Decision(Tier.NEVER, "invalid", None, "unknown tool")
    try:
        args = spec.args.model_validate(raw_args)
    except ValidationError as e:
        return Decision(Tier.NEVER, "invalid", None, e.errors()[0].get("msg", "invalid arguments"))
    err = args.check_time(now) if hasattr(args, "check_time") else None
    if err:
        return Decision(Tier.NEVER, "invalid", None, err)
    bad = _never(tool, args)
    if bad:
        return Decision(Tier.NEVER, "never", args, bad)
    side_effect = spec.side_effect and not (tool == "media" and getattr(args, "action") == "now_playing")
    if not side_effect:
        return Decision(Tier.AUTO, "ok", args)
    if tainted:
        return Decision(Tier.CONFIRM, "tainted", args)
    if named(spec, args, owner_text):
        return Decision(spec.tier, "named", args)
    return Decision(Tier.CONFIRM, "not_named", args)
