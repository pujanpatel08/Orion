from orion_brain.persona.plaintext import plain_text
from orion_brain.persona.stream_filter import SentenceFilter


def test_inline_math_loses_its_dollars():
    assert plain_text("$4$. Easy one.") == "4. Easy one."


def test_latex_operators_become_symbols():
    assert plain_text(r"Nope, $7 \times 13$ is 91.") == "Nope, 7 × 13 is 91."
    assert plain_text(r"$a \cdot b \div c \le d \ge e \neq f \approx g$") == "a · b ÷ c ≤ d ≥ e ≠ f ≈ g"


def test_fractions_roots_and_powers():
    assert plain_text(r"$\frac{1}{2}$ a cup") == "1/2 a cup"
    assert plain_text(r"$\sqrt{16} = 4$") == "√16 = 4"
    assert plain_text(r"$x^{2}$ and $10^3$") == "x^2 and 10^3"


def test_display_math_and_text_wrappers():
    assert plain_text(r"$$\text{total} = 12$$") == "total = 12"
    assert plain_text(r"\(3 + 4\) is \[7\]") == "3 + 4 is 7"


def test_markdown_emphasis_and_code_are_stripped():
    assert plain_text("It's **really** `npm test`, not *yarn*.") == "It's really npm test, not yarn."


def test_money_is_left_alone():
    assert plain_text("It costs $5 and the other is $12.") == "It costs $5 and the other is $12."
    assert plain_text("Between $5 and $10, roughly.") == "Between $5 and $10, roughly."


def test_plain_text_passes_through():
    s = "Spaces. Tabs look different in every editor, and life's too short."
    assert plain_text(s) == s


def test_filter_cleans_what_it_emits():
    f = SentenceFilter()
    assert f.feed(r"Nope, $7 \times 13$. ") == ["Nope, 7 × 13."]
    assert f.feed("It's **4**") == [] and f.finish() == ["It's 4"]
