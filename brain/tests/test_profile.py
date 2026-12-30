import random

from orion_brain.memory.profile import build_profile_card
from orion_brain.tokens import estimate_tokens


def row(category, text, confidence=0.9, pinned=0, created_at="2026-12-19T00:00:00.000+00:00", id="a", origin="import:claude_export"):
    return {"category": category, "text": text, "confidence": confidence, "pinned": pinned, "created_at": created_at,
            "id": id, "origin": origin}


def owner(n, text, **kw):
    """A fact the owner asked Orion to remember; a higher n is newer."""
    return row("other", text, confidence=1.0, created_at=f"2026-12-20T00:00:00.{n:03d}+00:00", id=f"o{n:03d}", origin="owner", **kw)


def full_import(n=60):
    return [row("interest", f"Interest number {i:03d} " + "x" * 40, id=f"i{i:03d}") for i in range(n)]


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


def test_a_remembered_fact_makes_it_onto_a_full_card():
    assert estimate_tokens(build_profile_card(full_import())) > 780  # full before the owner says anything
    card = build_profile_card(full_import() + [owner(1, "Parks on level 3.")])
    assert card.endswith("\n\n## Other\n- Parks on level 3.") and "Interest number 000" in card
    assert estimate_tokens(card) <= 800


def test_a_fact_too_long_to_fit_does_not_stop_shorter_ones():
    facts = [row("identity", "Goes by Sam.", id="a"), row("place", "y" * 2900, id="b"), row("tech_setup", "Uses a Mac.", id="c")]
    assert build_profile_card(facts) == "## Identity\n- Goes by Sam.\n\n## Tech setup\n- Uses a Mac."


def test_newest_remembered_facts_win_when_they_exceed_their_share():
    said = [owner(i, f"Remembered {i:03d} " + "z" * 40) for i in range(60)]
    kept = [i for i in range(60) if f"Remembered {i:03d}" in build_profile_card(full_import() + said)]
    assert kept == list(range(kept[0], 60)) and 0 < kept[0]
    others = "\n".join(["## Other"] + [f"- {f['text']}" for f in said[kept[0]:]])
    assert estimate_tokens(others) <= 400 < estimate_tokens(others + f"\n- {said[kept[0] - 1]['text']}")


def test_remembered_facts_may_use_room_the_imported_ones_leave():
    said = [owner(i, f"Remembered {i:03d} " + "z" * 40) for i in range(60)]
    card = build_profile_card(said + [row("identity", "Goes by Sam.")])
    assert "Goes by Sam." in card and "Remembered 059" in card and "Remembered 000" not in card
    assert 780 < estimate_tokens(card) <= 800


def test_pinned_facts_get_space_first():
    pinned = row("interest", "Pinned " + "p" * 2000, confidence=0.1, pinned=1, id="p")
    card = build_profile_card(full_import() + [pinned] + [owner(i, f"Remembered {i:03d} " + "z" * 40) for i in range(60)])
    assert "Pinned" in card and "Remembered 059" in card and estimate_tokens(card) <= 800


def test_any_order_and_size_gives_one_card_within_the_limit():
    rng = random.Random(3)
    cats = ["identity", "person", "interest", "other"]
    for _ in range(40):
        facts = [row(rng.choice(cats), f"Fact {i} " + "w" * rng.choice([5, 60, 290, 1500]), confidence=rng.choice([0.5, 0.9]),
                     pinned=int(rng.random() < 0.1), id=f"{i:03d}", origin=rng.choice(["owner", "import:claude_export"])) for i in range(50)]
        card = build_profile_card(facts)
        rng.shuffle(facts)
        assert build_profile_card(facts) == card
        assert estimate_tokens(card) <= 800 and card.splitlines()[-1].startswith("- ")
        assert all(b.startswith("- ") for a, b in zip(card.splitlines(), card.splitlines()[1:]) if a.startswith("## "))
