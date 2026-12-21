import re
from pathlib import Path

SRC = Path(__file__).parent.parent / "src"
BANNED = re.compile(r"\bsubprocess\b|\bosascript\b|os\.system|\bpyobjc\b|\bobjc\b|import Foundation|import EventKit")


def test_no_tcc_calls():
    hits = []
    for p in SRC.rglob("*.py"):
        for i, line in enumerate(p.read_text().splitlines(), 1):
            if BANNED.search(line):
                hits.append(f"{p.relative_to(SRC)}:{i}: {line.strip()}")
    assert not hits, hits
