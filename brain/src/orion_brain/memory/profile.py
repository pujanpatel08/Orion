"""Deterministic profile card built from active facts."""

from __future__ import annotations

from collections.abc import Mapping, Sequence

from orion_brain.tokens import estimate_tokens

CARD_TOKEN_LIMIT = 800
OWNER_TOKEN_SHARE = 400  # room kept for what the owner asked Orion to remember, headings included

HEADINGS = (
    ("identity", "Identity"), ("work_school", "Work and school"), ("project", "Projects"), ("person", "People"),
    ("place", "Places"), ("routine", "Routines"), ("preference", "Preferences"), ("interest", "Interests"),
    ("tech_setup", "Tech setup"), ("assistant_instruction", "How the owner likes replies"), ("other", "Other"),
)


def build_profile_card(facts: Sequence[Mapping]) -> str:
    return _render(choose_facts(facts))


def choose_facts(facts: Sequence[Mapping]) -> list[Mapping]:
    """The facts that fit on the card: pinned ones first, then the owner's newest up to their share, then the
    imported ones, then older ones of the owner's if there is still room. One that doesn't fit is skipped."""
    ordered = _in_card_order(facts)
    pinned = [f for f in ordered if f["pinned"]]
    owners = sorted((f for f in ordered if not f["pinned"] and f["origin"] == "owner"),
                    key=lambda f: (f["created_at"], f["id"]), reverse=True)
    imported = [f for f in ordered if not f["pinned"] and f["origin"] != "owner"]

    chosen = _add_fitting([], pinned, CARD_TOKEN_LIMIT)
    share: list[Mapping] = []
    waiting: list[Mapping] = []
    for f in owners:
        fits = _fits(share + [f], OWNER_TOKEN_SHARE) and _fits(chosen + share + [f], CARD_TOKEN_LIMIT)
        (share if fits else waiting).append(f)
    return _add_fitting(chosen + share, imported + waiting, CARD_TOKEN_LIMIT)


def _add_fitting(chosen: list[Mapping], more: Sequence[Mapping], limit: int) -> list[Mapping]:
    for f in more:
        if _fits(chosen + [f], limit):
            chosen = chosen + [f]
    return chosen


def _fits(facts: Sequence[Mapping], limit: int) -> bool:
    return estimate_tokens(_render(facts)) <= limit


def _in_card_order(facts: Sequence[Mapping]) -> list[Mapping]:
    rank = {cat: i for i, (cat, _) in enumerate(HEADINGS)}
    return sorted((f for f in facts if f["category"] in rank),
                  key=lambda f: (rank[f["category"]], -int(f["pinned"]), -float(f["confidence"]), f["created_at"], f["id"]))


def _render(facts: Sequence[Mapping]) -> str:
    ordered = _in_card_order(facts)
    blocks = []
    for cat, heading in HEADINGS:
        if group := [f"- {f['text']}" for f in ordered if f["category"] == cat]:
            blocks.append("\n".join([f"## {heading}", *group]))
    return "\n\n".join(blocks)
