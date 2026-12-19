"""Deterministic profile card built from active facts."""

from __future__ import annotations

from collections.abc import Mapping, Sequence

from orion_brain.tokens import estimate_tokens

CARD_TOKEN_LIMIT = 800

HEADINGS = (
    ("identity", "Identity"), ("work_school", "Work and school"), ("project", "Projects"), ("person", "People"),
    ("place", "Places"), ("routine", "Routines"), ("preference", "Preferences"), ("interest", "Interests"),
    ("tech_setup", "Tech setup"), ("assistant_instruction", "How the owner likes replies"), ("other", "Other"),
)


def build_profile_card(facts: Sequence[Mapping]) -> str:
    lines: list[str] = []
    card = ""
    for cat, heading in HEADINGS:
        group = sorted((f for f in facts if f["category"] == cat),
                       key=lambda f: (-int(f["pinned"]), -float(f["confidence"]), f["created_at"], f["id"]))
        if not group:
            continue
        for line in ([""] if lines else []) + [f"## {heading}"] + [f"- {f['text']}" for f in group]:
            candidate = "\n".join(lines + [line])
            if estimate_tokens(candidate) > CARD_TOKEN_LIMIT:
                return card
            lines.append(line)
            if line.startswith("- "):
                card = candidate  # the card only ever ends on a fact line, never a bare heading
    return card
