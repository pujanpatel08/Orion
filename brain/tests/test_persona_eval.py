import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parents[1] / "evals"))

from persona_eval import MAX_SENTENCES, MAX_WORDS, SEEDS, render_report, score_reply  # noqa: E402

CARD = (Path(__file__).parents[1] / "evals/eval_profile_card.md").read_text()


def test_short_clean_reply_passes(): assert score_reply("Canberra.", CARD).passed
def test_three_sentences_fail(): assert not score_reply("A. B. C.", CARD).passed
def test_41_words_fail(): assert not score_reply(" ".join(["word"] * 41) + ".", CARD).passed
def test_ungrounded_memory_fails(): assert not score_reply("Last time you said you hated cilantro.", CARD).passed
def test_grounded_coffee_passes(): assert score_reply("You take it black, no sugar.", CARD).passed


def test_eval_card_is_synthetic_and_scoped():
    assert "coffee black" in CARD and "dog" not in CARD.lower() and "restaurant" not in CARD.lower()


def test_thirty_prompts():
    prompts = json.loads((Path(__file__).parents[1] / "evals/persona_prompts.json").read_text())
    assert [p["id"] for p in prompts] == list(range(1, 31))


def test_constants_and_report_summary():
    assert (SEEDS, MAX_SENTENCES, MAX_WORDS) == ((1, 2, 3), 2, 40)
    rows = [{"id": 1, "cat": "c", "text": "yo", "expect": "e", "passed": True,
             "runs": [{"seed": 1, "reply": "Hey.", "hits": {}, "sentences": 1, "words": 1, "passed": True}]},
            {"id": 2, "cat": "c", "text": "q", "expect": "e", "passed": False,
             "runs": [{"seed": 1, "reply": "A. B. C.", "hits": {}, "sentences": 3, "words": 3, "passed": False}]}]
    assert "1/2 prompts passed" in render_report(rows)
