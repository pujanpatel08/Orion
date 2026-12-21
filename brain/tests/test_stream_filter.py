import time

from orion_brain.persona.stream_filter import SentenceFilter, split_sentences


def test_emits_only_complete_sentences():
    f = SentenceFilter()
    assert f.feed("Ninety-one isn't prime") == []
    assert f.feed(", it's 7 times 13. Neat") == ["Ninety-one isn't prime, it's 7 times 13."]
    assert f.finish() == ["Neat"]


def test_decimal_is_not_a_boundary():
    assert SentenceFilter().feed("It's 3.5 cups. Ok") == ["It's 3.5 cups."]


def test_strips_banned_opener():
    f = SentenceFilter()
    assert f.feed("Certainly! Here's the plan. ") == ["Here's the plan."] and f.dropped == 0


def test_drops_claimed_action_and_counts_it():
    f = SentenceFilter()
    assert f.feed("Hang tight, I'll bring you a glass of water. Drink it slowly. ") == ["Drink it slowly."]
    assert f.dropped == 1 and f.emitted == 1


def test_memory_needs_grounding():
    f = SentenceFilter(grounding="- Takes coffee black.")
    assert f.feed("Last time you said you hated cilantro. Last time you said you take it black. ") == \
        ["Last time you said you take it black."]


def test_everything_dropped():
    f = SentenceFilter()
    assert f.feed("I'm grabbing you some dumplings. ") + f.finish() == []
    assert (f.emitted, f.dropped) == (0, 1)


def test_split_sentences():
    assert split_sentences('I can\'t send texts yet. Try: "Running late."') == ["I can't send texts yet.", 'Try: "Running late."']


def test_curly_closing_quote_ends_a_sentence():
    assert split_sentences("He said \u201cHi.\u201d Then left.") == ["He said \u201cHi.\u201d", "Then left."]


def test_newline_is_a_boundary():
    f = SentenceFilter()
    assert f.feed("First line\nSecond line\n") == ["First line", "Second line"]


def test_long_punctuation_run_stays_fast():
    t = time.perf_counter()
    SentenceFilter().feed("." * 50000)
    split_sentences("!" * 50000 + '"' * 50000)
    assert time.perf_counter() - t < 2


def test_jab_clause_is_cut_and_the_answer_kept():
    f = SentenceFilter()
    assert f.feed("It's still 4, and I'm starting to think you're just trying to break me. ") == ["It's still 4."]
    assert f.feed("No, 7 × 13 = 91. I'm bored of your test questions. ") == ["No, 7 × 13 = 91."]
    assert f.dropped == 1


def test_jab_with_no_answer_is_dropped():
    f = SentenceFilter()
    assert f.feed("You really are stuck on this one. ") == [] and f.dropped == 1


def test_claim_without_tool_is_dropped():
    f = SentenceFilter()
    assert f.feed("I've set a timer for five minutes. Enjoy. ") == ["Enjoy."] and f.dropped == 1


def test_claim_with_successful_tool_passes():
    f = SentenceFilter(actions_done=["Start a 5 minutes timer"])
    assert f.feed("I've set a timer for five minutes. ") == ["I've set a timer for five minutes."]


def test_claim_unrelated_to_the_tool_is_still_dropped():
    f = SentenceFilter(actions_done=["Set volume to 30"])
    assert f.feed("I've set a reminder for you. ") == [] and f.dropped == 1
