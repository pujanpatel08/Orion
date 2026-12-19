"""Text folding for dedupe and evidence matching."""

from __future__ import annotations

import re
import unicodedata

_TABLE = str.maketrans({
    "\u2018": "'", "\u2019": "'", "\u201c": '"', "\u201d": '"',
    "\u2013": "-", "\u2014": "-", "\u2212": "-",
})


def fold(text: str) -> str:
    text = unicodedata.normalize("NFKC", text).translate(_TABLE)
    return re.sub(r"\s+", " ", text).strip().casefold()
