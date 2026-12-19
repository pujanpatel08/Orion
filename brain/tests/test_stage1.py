import pytest

from orion_brain.importer.sources import SourceItem
from orion_brain.importer.stage1 import category_hint, parse_claude_lines


def test_stated_lines():
    cands, rest = parse_claude_lines(SourceItem("profile.md", "# Profile\n- [stated] name: Sam\n- [stated] city: Pittsburgh\nLikes long walks.\n"))
    assert [c.text for c in cands] == ["name: Sam", "city: Pittsburgh"]
    assert (cands[0].evidence, cands[0].category, cands[0].confidence) == ("- [stated] name: Sam", "identity", 0.9)
    assert rest.strip() == "# Profile\nLikes long walks."


def test_dated_lines():
    cands, rest = parse_claude_lines(SourceItem("x.md", "## Career\n[2025-03-01] - Started at Acme\n[unknown] - Plays guitar\n"))
    assert [(c.text, c.valid_from) for c in cands] == [("Started at Acme", "2025-03-01"), ("Plays guitar", None)]
    assert rest == ""


@pytest.mark.parametrize("path,cat", [("profile.md", "identity"), ("areas/orion.md", "project"), ("people/mom.md", "person"),
    ("topics/jazz.md", "interest"), ("preferences.md", "assistant_instruction"), ("notes.txt", "other"), ("export/profile.md", "identity")])
def test_category_hint(path, cat):
    assert category_hint(path) == cat
