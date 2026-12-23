"""Answers that need no model and no Mac: sums, percentages, tips, unit conversions, a coin and dice."""
from __future__ import annotations

import math
import random
import re

_N = r"(-?\d[\d,]*(?:\.\d+)?|-?\.\d+)"
_ASK = re.compile(r"^(?:what(?:'s| is|s)|how much is|calculate|compute|work out)\s+", re.I)
_OPS = {"plus": "+", "+": "+", "minus": "-", "-": "-", "less": "-", "times": "*", "multiplied by": "*", "x": "*", "*": "*", "×": "*",
        "divided by": "/", "over": "/", "/": "/", "÷": "/"}
_BIN = re.compile(rf"{_N}\s*(plus|minus|less|times|multiplied by|divided by|over|[-+x*/×÷])\s*{_N}", re.I)
_PCT = re.compile(rf"{_N}\s*(?:%|percent) (?:of|off)\s*\$?{_N}", re.I)
_TIP = re.compile(rf"(?:an? )?{_N}\s*(?:%|percent) tip (?:on|for)\s*\$?{_N}(?: dollars| bucks)?", re.I)
_SPLIT = re.compile(rf"split \$?{_N}(?: dollars| bucks)? (?:by|between|among|across) {_N}(?: people| ways)?", re.I)

# Everything in one kind is measured in the first unit listed.
_KINDS: tuple[dict[str, float], ...] = (
    {"meter": 1, "kilometer": 1000, "centimeter": .01, "millimeter": .001, "mile": 1609.344, "yard": .9144, "foot": .3048, "inch": .0254},
    {"gram": 1, "kilogram": 1000, "milligram": .001, "pound": 453.59237, "ounce": 28.349523125, "stone": 6350.29318, "ton": 907184.74},
    {"liter": 1, "milliliter": .001, "gallon": 3.785411784, "quart": .946352946, "pint": .473176473, "cup": .2365882365,
     "tablespoon": .01478676478, "teaspoon": .00492892159},
    {"second": 1, "minute": 60, "hour": 3600, "day": 86400, "week": 604800},
    {"megabyte": 1, "kilobyte": .001, "gigabyte": 1000, "terabyte": 1_000_000},
)
_SHORT = {"m": "meter", "km": "kilometer", "k": "kilometer", "cm": "centimeter", "mm": "millimeter", "mi": "mile", "yd": "yard", "ft": "foot",
          "feet": "foot", "in": "inch", "inches": "inch", "g": "gram", "kg": "kilogram", "kilo": "kilogram", "mg": "milligram",
          "lb": "pound", "lbs": "pound", "oz": "ounce", "l": "liter", "litre": "liter", "ml": "milliliter", "tbsp": "tablespoon",
          "tsp": "teaspoon", "metre": "meter", "kilometre": "kilometer", "centimetre": "centimeter", "gb": "gigabyte", "mb": "megabyte",
          "tb": "terabyte", "kb": "kilobyte", "sec": "second", "min": "minute", "hr": "hour",
          "f": "fahrenheit", "c": "celsius", "degrees fahrenheit": "fahrenheit", "degrees celsius": "celsius"}
_PLURAL = {"foot": "feet", "inch": "inches", "stone": "stone"}
_U = r"((?:degrees )?[a-z]+)"
_CONV = (re.compile(rf"(?:convert )?{_N} ?{_U} (?:to|into|in) {_U}", re.I), re.compile(rf"how many {_U} (?:are |is )?(?:in|are in) (?:{_N}|an?) ?{_U}", re.I))


def _f(s: str) -> float:
    return float(s.replace(",", ""))


def _say(v: float, money: bool = False) -> str:
    if money:
        return f"${v:,.2f}"
    if not math.isfinite(v):
        raise ValueError
    r = round(v, 2) if abs(v) >= .01 else float(f"{v:.3g}")
    return f"{int(r):,}" if r == int(r) else f"{r:,}"


def _unit(raw: str) -> str | None:
    u = raw.lower().strip()
    if u in _SHORT:
        return _SHORT[u]
    s = u.removesuffix("s")
    s = _SHORT.get(s, s)
    return s if s in ("fahrenheit", "celsiu") or any(s in k for k in _KINDS) else None


def _convert(v: float, a: str, b: str) -> str | None:
    ua, ub = _unit(a), _unit(b)
    if ua is None or ub is None:
        return None
    ua, ub = ("celsius" if u == "celsiu" else u for u in (ua, ub))
    if {ua, ub} == {"celsius", "fahrenheit"}:
        out = v * 9 / 5 + 32 if ua == "celsius" else (v - 32) * 5 / 9
        return f"{_say(round(out, 1))} degrees {ub.title()}."
    for k in _KINDS:
        if ua in k and ub in k:
            out = v * k[ua] / k[ub]
            return f"{_say(out)} {ub if out == 1 else _PLURAL.get(ub, ub + 's')}."
    return None


def quick_answer(text: str, rng: random.Random | None = None) -> str | None:
    """`text` is already cleaned (no wake word, no please). The whole request has to be the question."""
    rng = rng or random.SystemRandom()
    t = _ASK.sub("", text.strip().rstrip("?.! ")).strip()
    low = t.lower()
    if len(t) > 100:
        return None
    if re.fullmatch(r"(?:flip|toss) a coin|heads or tails", low):
        return rng.choice(("Heads.", "Tails."))
    if re.fullmatch(r"roll (?:a |the )?(?:die|dice)", low):
        return f"{rng.randint(1, 6)}."
    if m := re.fullmatch(r"(?:pick|choose|give me)(?: me)? a (?:random )?number (?:between|from) (\d{1,9}) (?:and|to) (\d{1,9})", low):
        a, b = sorted((int(m[1]), int(m[2])))
        return f"{rng.randint(a, b)}."
    try:
        if m := _TIP.fullmatch(t):
            tip = _f(m[1]) * _f(m[2]) / 100
            return f"{_say(tip, True)}, so {_say(_f(m[2]) + tip, True)} in all."
        if m := _PCT.fullmatch(t):
            part = _f(m[1]) * _f(m[2]) / 100
            return f"{_say(_f(m[2]) - part if ' off' in low else part)}."
        if m := _SPLIT.fullmatch(t):
            return f"{_say(_f(m[1]) / _f(m[2]), True)} each."
        if m := re.fullmatch(rf"(?:the )?square root of {_N}", t, re.I):
            return f"{_say(math.sqrt(_f(m[1])))}."
        if m := re.fullmatch(rf"{_N} squared", t, re.I):
            return f"{_say(_f(m[1]) ** 2)}."
        if m := _BIN.fullmatch(t):
            a, b, op = _f(m[1]), _f(m[3]), _OPS[m[2].lower()]
            return f"{_say({'+': lambda: a + b, '-': lambda: a - b, '*': lambda: a * b, '/': lambda: a / b}[op]())}."
        if m := _CONV[0].fullmatch(t):
            return _convert(_f(m[1]), m[2], m[3])
        if m := _CONV[1].fullmatch(t):
            return _convert(_f(m[2]) if m[2] else 1.0, m[3], m[1])
    except (ValueError, ZeroDivisionError, OverflowError):
        return "That one doesn't have an answer." if "/" in low or "divided" in low or "root" in low else None
    return None
