from __future__ import annotations

import os
import re
import unicodedata
from dataclasses import dataclass
from datetime import datetime
from pathlib import PurePosixPath
from typing import Literal
from urllib.parse import urlparse

from pydantic import BaseModel, ValidationError

from ..persona.checks import normalize
from .registry import REGISTRY, Tier, ToolSpec

Reason = Literal["ok", "named", "not_named", "tainted", "never", "invalid", "personal", "leaves_mac", "changes_app"]

EXEC_SUFFIXES = {".app", ".command", ".sh", ".tool", ".pkg", ".dmg", ".workflow", ".scpt", ".terminal",
                 ".webloc", ".jar", ".py", ".fileloc", ".inetloc", ".mpkg", ".mobileconfig", ".prefpane",
                 ".ftploc", ".afploc", ".mailloc", ".vncloc", ".url"}
PROTECTED_APPS = {"orion", "finder", "loginwindow", "dock", "systemuiserver", "system ui server"}
# Secrets, security settings and Orion itself: never read or worked through their menus.
# Money, sending and permissions stay with the owner, whatever the button is in. Kept equal to ActionPolicy.swift.
BLOCKED_CLICKS = {"send", "buy", "pay", "payment", "purchase", "checkout", "donate", "subscribe", "transfer", "withdraw", "trade", "sell", "bid",
                  "allow", "authorize", "authorise", "grant", "approve"}
ORDER_WORDS = {"place", "now", "confirm", "submit", "complete", "my", "your"}
BLOCKED_FIELDS = {"password", "passcode", "passphrase", "pin", "cvv", "cvc", "ssn", "iban", "passport", "otp"}
BLOCKED_FIELD_PAIRS = {("card", "number"), ("security", "code"), ("social", "security"), ("routing", "number"), ("account", "number"), ("verification", "code"),
                       ("credit", "card"), ("debit", "card"), ("api", "key")}
TERMINALS = {"terminal", "iterm", "iterm2", "ghostty", "warp", "kitty", "alacritty", "wezterm", "hyper", "tabby", "script editor"}
PRIVATE_APPS = {"passwords", "keychain access", "1password", "bitwarden", "lastpass", "dashlane", "keepassxc", "system settings", "system preferences", "orion"}
STOPWORDS = {"a", "an", "the", "to", "me", "my", "for", "of", "on", "at", "in", "and", "please", "can", "you",
             "could", "would", "i", "it", "that", "this", "some", "up", "app"}


HOST_TOKEN = re.compile(r"[a-z0-9-]+(?:\.[a-z0-9-]+)+")
# Enough of the public suffix list for "open github" style requests; anything else asks first. The
# hosting suffixes (github.io and friends) host other people's sites, so a bare word never names one.
SUFFIXES = ("co.uk", "com", "org", "net", "io", "dev", "app", "edu", "gov")
HOSTING_SUFFIXES = ("github.io", "netlify.app", "vercel.app", "pages.dev", "herokuapp.com", "web.app")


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
    return [_fold(w) for w in _raw_words(text)]


def _raw_words(text: str) -> list[str]:
    s = normalize(text).lower().replace("'s", "").replace("'", "")
    return re.findall(r"[^\W_]+", s)  # Unicode letters and digits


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
    elif tool in ("app_items", "app_read", "app_object", "app_menu"):
        n = args.app.strip().lower().removesuffix(".app")  # type: ignore[attr-defined]
        if n in PRIVATE_APPS or n.startswith("1password"):
            return "private app"
        if tool == "app_menu" and _words(args.item.split(" > ")[-1])[:1] == ["send"]:  # type: ignore[attr-defined]
            return "sending has its own tool"
    elif tool.startswith("ui_"):
        n = normalize(args.app).strip().lower().removesuffix(".app")  # type: ignore[attr-defined]
        if n in PRIVATE_APPS or n.startswith("1password"):
            return "private app"
        if tool == "ui_click" and blocked_click(args.name):  # type: ignore[attr-defined]
            return "a button for the owner"
        if tool == "ui_type":
            if blocked_field(args.name):  # type: ignore[attr-defined]
                return "a private field"
            if n in TERMINALS:
                return "terminal"
            if any(unicodedata.category(c) in ("Cc", "Zl", "Zp") for c in args.text):  # type: ignore[attr-defined]
                return "control character"
    elif tool == "quit_app":
        n = normalize(args.name).strip().lower()  # type: ignore[attr-defined]
        n = n[:-4] if n.endswith(".app") else n
        if n in PROTECTED_APPS:
            return "protected app"
    return None


def _strip_www(host: str) -> str:
    return host[4:] if host.startswith("www.") else host


def _main_label(host: str) -> str | None:
    """The one label left of a known public suffix: github for github.com. Any further subdomain
    (docs.github.com) gives None, so a bare name opens only the exact site."""
    if any(host.endswith("." + h) for h in HOSTING_SUFFIXES):
        return None
    for suffix in sorted(SUFFIXES, key=len, reverse=True):
        if host.endswith("." + suffix):
            rest = host[: -len(suffix) - 1]
            return rest if rest and "." not in rest else None
    return None


def url_named(host: str, owner_text: str) -> bool:
    """Did the owner name this host? A host-like word must be the host or a dot-bounded parent
    domain of it. A bare word counts only when it is the registrable domain's main label."""
    host = _strip_www((host or "").lower())
    if not host:
        return False
    ot = normalize(owner_text).lower()
    tokens = [_strip_www(t) for t in HOST_TOKEN.findall(ot)]
    if any(host == t or host.endswith("." + t) for t in tokens):
        return True
    label = _main_label(host)
    return bool(label) and _fold(label) in set(_words(HOST_TOKEN.sub(" ", ot)))


def verb_said(spec: ToolSpec, owner_text: str) -> bool:
    """Did the owner use any of the words that ask for this tool?"""
    owner = set(_words(owner_text))
    return not spec.verbs or any(_fold(v) in owner for v in spec.verbs)


def named(spec: ToolSpec, args: BaseModel, owner_text: str) -> bool:
    owner = set(_words(owner_text))
    if not verb_said(spec, owner_text):
        return False
    for field in spec.named_args:
        value = getattr(args, field, None)
        if not value:
            continue
        if field == "url":
            if not url_named(urlparse(value.strip()).hostname or "", owner_text):
                return False
            continue
        if field == "path":
            value = PurePosixPath(value).stem
        need = [w for w in _words(value) if w not in STOPWORDS]
        if not need or not all(w in owner for w in need):
            return False
    return True


def disguised(name: str) -> bool:
    """Hidden characters, or Latin letters mixed with Greek or Cyrillic ones that look the same."""
    return any(unicodedata.category(c) in ("Cf", "Cc") for c in name) or (
        any(c.isascii() and c.isalpha() for c in name) and any(0x370 <= ord(c) <= 0x52F for c in name))


def spelled(name: str) -> set[str]:
    """The words, and what any words in a row spell together: "B U Y now" says buy."""
    raw = _raw_words(name)
    out = {_fold(w) for w in raw}
    for i in range(len(raw)):
        run = raw[i]
        for nxt in raw[i + 1:i + 24]:
            run += nxt
            if len(run) > 24:
                break
            out.add(_fold(run))
    return out


def blocked_click(name: str) -> bool:
    w = _words(name)
    said = spelled(name)
    return (disguised(name) or bool(BLOCKED_CLICKS & said) or ("check", "out") in zip(w, w[1:])
            or ("order" in said and ("".join(w) == "order" or bool(ORDER_WORDS & said)))
            or has_price(name))


_CODES = "usd|eur|gbp|inr|rs|cad|aud|nzd|jpy|cny|chf|sek|nok|dkk|sgd|hkd|krw|brl|mxn|zar|aed|btc|eth|usdt|usdc"
_PRICE = re.compile(rf"(\$|\b({_CODES}))\.?\s*\d|\d\s*(\$|({_CODES})\b)")


def has_price(name: str) -> bool:
    """A price on a button is a purchase, in any currency: "$5", "4,99 €", "USD 5"."""
    def plain(s: str) -> str:
        return "".join("$" if unicodedata.category(c) == "Sc" else c for c in s)
    return bool(_PRICE.search(plain(normalize(plain(name))).lower()))


def blocked_field(name: str) -> bool:
    return disguised(name) or bool((BLOCKED_FIELDS | {a + b for a, b in BLOCKED_FIELD_PAIRS}) & spelled(name))


def _names_program(text: str) -> bool:
    """A word like setup.pkg or install.sh."""
    return any(PurePosixPath(w.strip("\"'“”‘’()[],;:!?.")).suffix.lower() in EXEC_SUFFIXES for w in text.split())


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
    # The top headlines and the weather here send nothing the owner or the model wrote.
    asks_nothing = (tool == "look_up" and not args.query) or (tool == "weather" and not args.place)  # type: ignore[attr-defined]
    side_effect = spec.side_effect and not asks_nothing and not (tool == "media" and getattr(args, "action") == "now_playing")
    if not side_effect:
        return Decision(Tier.AUTO, "ok", args)
    if spec.tier == Tier.CONFIRM:
        return Decision(Tier.CONFIRM, "changes_app" if tool.startswith(("app_", "ui_")) else "leaves_mac", args)  # a message or a call: always asks, whoever worded it
    if tainted:
        return Decision(Tier.CONFIRM, "tainted", args)
    if tool == "close_tab" and not args.site and "tab" not in _words(owner_text):  # type: ignore[attr-defined]
        return Decision(Tier.CONFIRM, "not_named", args)  # "close Notes" must not close the tab in front
    if tool == "run_shortcut" and _names_program(f"{owner_text} {args.name}"):  # type: ignore[attr-defined]
        return Decision(Tier.CONFIRM, "not_named", args)  # "run setup.pkg" means a file, not a Shortcut
    if tool == "mac_control" and args.action == "sleep_display" and {"night", "goodnight", "bed", "sleep"} & set(_words(owner_text)):  # type: ignore[attr-defined]
        return Decision(Tier.AUTO, "named", args)  # "good night" turns the screen off, and nothing else
    if named(spec, args, owner_text):
        return Decision(spec.tier, "named", args)
    return Decision(Tier.CONFIRM, "not_named", args)
