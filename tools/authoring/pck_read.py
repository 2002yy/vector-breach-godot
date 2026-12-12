"""Streaming read-only Godot 4 (v4) PCK reader.

Used by the candidate gate to compare radar receipts with the bytes that are
actually inside the shipped packs. The main pack is several gigabytes, so the
directory is parsed with explicit reads and file digests are streamed.
"""

from __future__ import annotations

import hashlib
import struct
from pathlib import Path

MAGIC = b"GDPC"
VERSION = 4
HEADER_BYTES = 40
MAX_PATH_BYTES = 4096


class PackArchive:
    """Read-only view of one PCK; names are the pack's `res://` relative paths."""

    def __init__(self, path: Path):
        self.path = Path(path)
        if not self.path.is_file():
            raise ValueError(f"Missing pack: {self.path}")
        self.total_bytes = self.path.stat().st_size
        with self.path.open("rb") as stream:
            header = stream.read(HEADER_BYTES)
            if len(header) != HEADER_BYTES or header[:4] != MAGIC:
                raise ValueError(f"Not a Godot PCK: {self.path}")
            version = struct.unpack_from("<I", header, 4)[0]
            if version != VERSION:
                raise ValueError(f"Unsupported PCK version {version}: {self.path}")
            self.file_base = struct.unpack_from("<Q", header, 24)[0]
            self.dir_offset = struct.unpack_from("<Q", header, 32)[0]
            if not 0 < self.file_base <= self.dir_offset < self.total_bytes:
                raise ValueError(f"Implausible PCK layout: {self.path}")
            stream.seek(self.dir_offset)
            count_raw = stream.read(4)
            if len(count_raw) != 4:
                raise ValueError(f"Truncated PCK directory: {self.path}")
            count = struct.unpack("<I", count_raw)[0]
            self.entries: dict[str, tuple[int, int]] = {}
            for _ in range(count):
                length_raw = stream.read(4)
                if len(length_raw) != 4:
                    raise ValueError(f"Truncated PCK entry: {self.path}")
                length = struct.unpack("<I", length_raw)[0]
                if not 0 < length <= MAX_PATH_BYTES:
                    raise ValueError(f"Invalid PCK path length: {self.path}")
                name = stream.read(length).decode("utf-8").rstrip("\x00 ")
                record = stream.read(36)
                if len(record) != 36:
                    raise ValueError(f"Truncated PCK entry: {self.path}")
                offset, size = struct.unpack_from("<QQ", record, 0)
                if self.file_base + offset + size > self.total_bytes:
                    raise ValueError(f"PCK entry outside file: {name}")
                self.entries[name] = (offset, size)

    def __contains__(self, name: str) -> bool:
        return name in self.entries

    def has(self, name: str) -> bool:
        return name in self.entries

    def size(self, name: str) -> int:
        return self.entries[name][1]

    def read(self, name: str, limit: int | None = None) -> bytes:
        offset, size = self.entries[name]
        if limit is not None and size > limit:
            raise ValueError(f"Refusing to read {size} bytes: {name}")
        with self.path.open("rb") as stream:
            stream.seek(self.file_base + offset)
            blob = stream.read(size)
        if len(blob) != size:
            raise ValueError(f"Truncated PCK member: {name}")
        return blob

    def sha256(self, name: str) -> str:
        offset, size = self.entries[name]
        digest = hashlib.sha256()
        with self.path.open("rb") as stream:
            stream.seek(self.file_base + offset)
            remaining = size
            while remaining:
                chunk = stream.read(min(remaining, 1 << 20))
                if not chunk:
                    raise ValueError(f"Truncated PCK member: {name}")
                digest.update(chunk)
                remaining -= len(chunk)
        return digest.hexdigest()
