#!/usr/bin/env python3
"""Pack MaterialFileIcons SVG files into a single deterministic binary archive for macOS."""

import argparse
import os
from pathlib import Path
import struct

MAGIC = b"FGIC"
VERSION = 1


def build_pack_from_files(entries: list[Path]) -> bytes:
    entries = sorted(entries, key=lambda path: path.stem)
    if not entries:
        raise SystemExit("No SVG icons found")
    chunks = [MAGIC, struct.pack("<II", VERSION, len(entries))]
    for path in entries:
        name_bytes = path.stem.encode("utf-8")
        data_bytes = path.read_bytes()
        chunks.append(struct.pack("<H", len(name_bytes)))
        chunks.append(name_bytes)
        chunks.append(struct.pack("<I", len(data_bytes)))
        chunks.append(data_bytes)
    return b"".join(chunks)


def build_pack(icons_directory: Path) -> bytes:
    return build_pack_from_files(list(icons_directory.glob("*.svg")))


def read_pack(data: bytes) -> dict[str, bytes]:
    if len(data) < 12 or data[:4] != MAGIC:
        raise ValueError("Invalid icon pack magic")
    version, count = struct.unpack_from("<II", data, 4)
    if version != VERSION:
        raise ValueError(f"Unsupported icon pack version: {version}")
    offset = 12
    result = {}
    for _ in range(count):
        (name_len,) = struct.unpack_from("<H", data, offset)
        offset += 2
        name = data[offset:offset + name_len].decode("utf-8")
        offset += name_len
        (data_len,) = struct.unpack_from("<I", data, offset)
        offset += 4
        result[name] = data[offset:offset + data_len]
        offset += data_len
    if offset != len(data):
        raise ValueError("Trailing bytes in icon pack")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Icons directory, or .xcfilelist when --xcfilelist is set")
    parser.add_argument("output_file", type=Path)
    parser.add_argument("--xcfilelist", action="store_true")
    args = parser.parse_args()
    if args.xcfilelist:
        srcroot = os.environ.get("SRCROOT", "")
        files = []
        for raw_line in args.source.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip().replace("$(SRCROOT)", srcroot)
            if line.endswith(".svg"):
                files.append(Path(line))
        payload = build_pack_from_files(files)
    else:
        payload = build_pack(args.source)
    args.output_file.parent.mkdir(parents=True, exist_ok=True)
    if not args.output_file.exists() or args.output_file.read_bytes() != payload:
        args.output_file.write_bytes(payload)


if __name__ == "__main__":
    main()
