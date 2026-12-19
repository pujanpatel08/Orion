from orion_brain.memory.profile import build_profile_card
from orion_brain.tokens import estimate_tokens


def row(category, text, confidence=0.9, pinned=0, created_at="2026-12-19T00:00:00.000+00:00", id="a"):
    return {"category": category, "text": text, "confidence": confidence, "pinned": pinned, "created_at": created_at, "id": id}


def test_card_order_and_determinism():
    facts = [row("preference", "Takes coffee black.", id="b"), row("identity", "Goes by Sam.", id="a")]
    card = build_profile_card(facts)
    assert card == "## Identity\n- Goes by Sam.\n\n## Preferences\n- Takes coffee black."
    assert build_profile_card(list(reversed(facts))) == card


def test_card_stays_within_800_tokens_and_keeps_best_first():
    facts = [row("interest", f"Interest number {i:03d} " + "x" * 40, confidence=i / 1000, id=f"{i:03d}") for i in range(300)]
    card = build_profile_card(facts)
    assert estimate_tokens(card) <= 800 and "Interest number 299" in card and "Interest number 000" not in card


def test_empty_and_instruction_heading():
    assert build_profile_card([]) == ""
    assert build_profile_card([row("assistant_instruction", "Prefers short replies.")]).startswith("## How the owner likes replies")


def test_card_never_ends_on_a_bare_heading():
    filler = [row("identity", "y" * 2780, id="a")]  # about 795 tokens, leaving no room for another fact
    card = build_profile_card(filler + [row("other", "Likes tea.", id="b")])
    assert card == "## Identity\n- " + "y" * 2780
