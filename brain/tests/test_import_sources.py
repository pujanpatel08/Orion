import zipfile

import pytest

from orion_brain.importer.sources import (
    MAX_MEMBER_BYTES,
    ImportRejected,
    SourceItem,
    check_import_path,
    read_items,
)
from zipfactory import make_zip


def test_reads_text_members_and_memories_json(tmp_path):
    z = make_zip(tmp_path / "e.zip", {"profile.md": b"- [stated] name: Sam\n", "people/mom.md": b"x\n", "notes.txt": b"n\n",
                                      "memories.json": b'{"memories": [{"text": "Likes jazz"}]}', "img.png": b"\x89PNG"})
    items = read_items(z)
    assert [i.source_id for i in items] == ["memories.json", "notes.txt", "people/mom.md", "profile.md"]
    assert items[0].text.strip() == "Likes jazz"


def test_skips_chat_logs_traversal_absolute_symlink_and_macosx(tmp_path):
    z = make_zip(tmp_path / "e.zip", {"conversations.json": b"[]", "projects.json": b"[]", "users.json": b"[]",
                                      "../escape.md": b"x", "/abs.md": b"x", "__MACOSX/._a.md": b"x", "good.md": b"ok"},
                 symlinks={"link.md": "/etc/passwd"})
    assert [i.source_id for i in read_items(z)] == ["good.md"]


@pytest.mark.parametrize("members", [{f"f{i}.md": b"x" for i in range(501)}, {"big.md": b"x" * (2 * 1024 * 1024 + 1)},
                                     {f"f{i}.md": b"x" * (2 * 1024 * 1024 - 1) for i in range(11)}])
def test_caps(tmp_path, members):
    with pytest.raises(ImportRejected):
        read_items(make_zip(tmp_path / "e.zip", members))


def test_zip_bomb_is_rejected_without_full_decompression(tmp_path, monkeypatch):
    z = tmp_path / "bomb.zip"
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED) as zf, zf.open("bomb.md", "w") as m:
        for _ in range(200):
            m.write(b"\0" * (1024 * 1024))
    sizes, real = [], zipfile.ZipExtFile.read

    def spy(self, n=-1):
        sizes.append(n)
        return real(self, n)

    monkeypatch.setattr(zipfile.ZipExtFile, "read", spy)
    with pytest.raises(ImportRejected):
        read_items(z)
    assert sizes and all(0 <= n <= MAX_MEMBER_BYTES + 1 for n in sizes)


def test_bad_inputs(tmp_path):
    (tmp_path / "a.pdf").write_bytes(b"%PDF")
    (tmp_path / "b.zip").write_bytes(b"nope")
    for p in (tmp_path / "a.pdf", tmp_path / "b.zip"):
        with pytest.raises(ImportRejected):
            read_items(p)
    (tmp_path / "c.md").write_bytes(b"caf\xe9")
    assert read_items(tmp_path / "c.md") == [SourceItem("c.md", "caf\ufffd")]


def test_path_must_be_inside_imports(tmp_path):
    imports = tmp_path / "imports"
    imports.mkdir()
    (imports / "ok.md").write_text("x")
    (tmp_path / "out.md").write_text("x")
    (imports / "link.md").symlink_to(tmp_path / "out.md")
    assert check_import_path(imports / "ok.md", imports) == (imports / "ok.md").resolve()
    for p in (tmp_path / "out.md", imports / "link.md", imports / "missing.md"):
        with pytest.raises(ImportRejected):
            check_import_path(p, imports)


def test_damaged_member_is_rejected(tmp_path):
    z = tmp_path / "crc.zip"
    with zipfile.ZipFile(z, "w", zipfile.ZIP_STORED) as zf:
        zf.writestr("a.md", b"hello world")
    raw = bytearray(z.read_bytes())
    raw[raw.find(b"hello")] = ord("j")  # data no longer matches its CRC-32
    z.write_bytes(bytes(raw))
    with pytest.raises(ImportRejected):
        read_items(z)


def test_odd_memories_json_never_escapes(tmp_path):
    deep = make_zip(tmp_path / "deep.zip", {"memories.json": b"[" * 100_000 + b"]" * 100_000})
    assert read_items(deep) == [SourceItem("memories.json", "")]
    lone = make_zip(tmp_path / "lone.zip", {"memories.json": b'["a\\ud800b"]'})
    read_items(lone)[0].text.encode("utf-8")  # no lone surrogate survives
