"""Turns the bits of LaTeX and Markdown a model slips into chat into plain text.

The popup shows replies as plain text, so `$7 \\times 13$` must read `7 × 13`. The rules ask
for plain text too; this is the code-side guarantee. Money like `$5 and $10` is left alone.
"""

from __future__ import annotations

import re

_COMMANDS = {
    "times": "×", "cdot": "·", "div": "÷", "pm": "±", "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥",
    "neq": "≠", "ne": "≠", "approx": "≈", "infty": "∞", "pi": "π", "degree": "°", "circ": "°",
    "to": "→", "rightarrow": "→", "ldots": "...", "dots": "...", "percent": "%", "%": "%",
    "quad": " ", ",": " ", ";": " ", "!": "",
}
_COMMAND_RE = re.compile(r"\\(" + "|".join(re.escape(k) for k in sorted(_COMMANDS, key=len, reverse=True)) + r")(?![A-Za-z])")
_FRAC_RE = re.compile(r"\\[dt]?frac\{([^{}]*)\}\{([^{}]*)\}")
_SQRT_RE = re.compile(r"\\sqrt\{([^{}]*)\}")
_TEXT_RE = re.compile(r"\\(?:text|mathrm|mathbf|textbf|mathit|operatorname)\{([^{}]*)\}")
_POWER_RE = re.compile(r"([\^_])\{([^{}]*)\}")

_DISPLAY_RE = re.compile(r"\$\$(.+?)\$\$|\\\[(.+?)\\\]|\\\((.+?)\\\)", re.S)
# `$...$` with no space just inside either dollar and no digit right after the closing one,
# so "$5 and $10" (money) never matches.
_INLINE_RE = re.compile(r"(?<![\\$])\$(?!\s)([^$\n]+?)(?<!\s)\$(?!\d)")

_BOLD_RE = re.compile(r"(\*\*|__)(?=\S)(.+?)(?<=\S)\1")
_ITALIC_RE = re.compile(r"(?<![\w*])\*(?=\S)([^*\n]+?)(?<=\S)\*(?![\w*])")
_CODE_RE = re.compile(r"`([^`\n]+)`")


def _math(body: str) -> str:
    s = _TEXT_RE.sub(r"\1", body)
    s = _FRAC_RE.sub(r"\1/\2", s)
    s = _SQRT_RE.sub(r"√\1", s)
    s = _POWER_RE.sub(r"\1\2", s)
    s = _COMMAND_RE.sub(lambda m: _COMMANDS[m.group(1)], s)
    s = s.replace("{", "").replace("}", "")
    return re.sub(r"\s+", " ", s).strip()


def plain_text(text: str) -> str:
    s = _DISPLAY_RE.sub(lambda m: _math(next(g for g in m.groups() if g is not None)), text)
    s = _INLINE_RE.sub(lambda m: _math(m.group(1)), s)
    if "\\" in s:  # bare LaTeX outside dollars, e.g. "7 \times 13"
        s = _COMMAND_RE.sub(lambda m: _COMMANDS[m.group(1)], _FRAC_RE.sub(r"\1/\2", s))
    s = _CODE_RE.sub(r"\1", s)
    s = _BOLD_RE.sub(r"\2", s)
    return _ITALIC_RE.sub(r"\1", s)
