"""Read import files (zip, markdown, text) with hard caps and path guards."""
from __future__ import annotations

import json
import stat
import zipfile
import zlib
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

MAX_MEMBERS = 500
MAX_MEMBER_BYTES = 2 * 1024 * 1024
MAX_TOTAL_BYTES = 20 * 1024 * 1024
SKIPPED_JSON = {"conversations.json", "projects.json", "users.json"}
TEXT_EXTS = {".md", ".markdown", ".txt"}
# What a damaged, truncated or encrypted member can raise while being read.
_ZIP_READ_ERRORS = (zipfile.BadZipFile, zlib.error, RuntimeError, NotImplementedError, EOFError, OSError)


@dataclass(frozen=True)
class SourceItem:
    source_id: str
    text: str


class ImportRejected(ValueError):
    pass


def check_import_path(path: Path, imports_dir: Path) -> Path:
    base = imports_dir.resolve()
    try:
        resolved = Path(path).resolve(strict=True)
    except (OSError, RuntimeError) as exc:
        raise ImportRejected("file not found") from exc
    if not resolved.is_file():
        raise ImportRejected("not a regular file")
    if not resolved.is_relative_to(base):
        raise ImportRejected("file is outside the imports folder")
    return resolved


def _decode(data: bytes) -> str:
    return data.decode("utf-8", errors="replace")


def _leaves(node) -> list[str]:
    if isinstance(node, str):
        return [node]
    if isinstance(node, dict):
        return [s for v in node.values() for s in _leaves(v)]
    if isinstance(node, list):
        return [s for v in node for s in _leaves(v)]
    return []


def _json_text(data: bytes) -> str:
    try:
        text = "\n".join(_leaves(json.loads(_decode(data))))
    except (ValueError, RecursionError):  # bad JSON, or nesting too deep to walk
        return ""
    # A "\ud800" escape decodes to a lone surrogate, which SQLite and the socket cannot encode.
    return text.encode("utf-8", errors="replace").decode("utf-8")


def _wanted(name: str) -> bool:
    p = PurePosixPath(name)
    if name.startswith("/") or ".." in p.parts or name.startswith("__MACOSX/") or name.endswith("/"):
        return False
    if p.name in SKIPPED_JSON:
        return False
    ext = p.suffix.lower()
    if ext == ".json":
        return p.name.startswith("memories")
    return ext in TEXT_EXTS


def _read_zip(path: Path) -> list[SourceItem]:
    try:
        zf = zipfile.ZipFile(path)
    except (zipfile.BadZipFile, OSError) as exc:
        raise ImportRejected("not a zip file") from exc
    items: list[SourceItem] = []
    with zf:
        infos = zf.infolist()
        if len(infos) > MAX_MEMBERS:
            raise ImportRejected("too many files in the zip")
        total = 0
        for info in infos:
            if stat.S_ISLNK(info.external_attr >> 16) or not _wanted(info.filename):
                continue
            remaining = MAX_TOTAL_BYTES - total
            try:
                with zf.open(info) as f:
                    data = f.read(min(MAX_MEMBER_BYTES, remaining) + 1)
            except _ZIP_READ_ERRORS as exc:
                raise ImportRejected("a file in the zip is damaged or encrypted") from exc
            if len(data) > MAX_MEMBER_BYTES:
                raise ImportRejected("a file in the zip is too large")
            total += len(data)
            if total > MAX_TOTAL_BYTES:
                raise ImportRejected("the zip is too large")
            if info.filename.lower().endswith(".json"):
                text = _json_text(data)
            else:
                text = _decode(data)
            items.append(SourceItem(info.filename, text))
    return sorted(items, key=lambda i: i.source_id)


def read_items(path: Path) -> list[SourceItem]:
    path = Path(path)
    ext = path.suffix.lower()
    if ext == ".zip":
        return _read_zip(path)
    if ext in TEXT_EXTS:
        try:
            data = path.read_bytes()
        except OSError as exc:
            raise ImportRejected("could not read the file") from exc
        return [SourceItem(path.name, _decode(data))]
    raise ImportRejected("unsupported file type")
