#!/usr/bin/env python3
"""Generate fixed little-endian TIFF fixtures and check a writer's strip bytes."""

import hashlib
from pathlib import Path
from struct import pack, pack_into, unpack_from
import sys


def gray_tiff(width, height, rows):
    pixels = bytes((x * 19 + y * 7) % 256 for y in range(height) for x in range(width))
    sizes = [width * min(rows, height - y) for y in range(0, height, rows)]
    tags = 10
    table = 8 + 2 + tags * 12 + 4
    counts = table + 4 * len(sizes)
    position = counts + 4 * len(sizes)
    offsets = []
    for size in sizes:
        offsets.append(position)
        position += size
    fields = [
        (256, 4, 1, width), (257, 4, 1, height), (258, 3, 1, 8),
        (259, 3, 1, 1), (262, 3, 1, 1), (273, 4, len(sizes), table),
        (277, 3, 1, 1), (278, 4, 1, rows), (279, 4, len(sizes), counts),
        (284, 3, 1, 1),
    ]
    assert len(sizes) > 1
    directory = b"".join(pack("<HHII", *field) for field in fields)
    tables = b"".join(pack("<I", value) for value in offsets + sizes)
    return pack("<2sHIH", b"II", 42, 8, tags) + directory + pack("<I", 0) + tables + pixels, pixels


def change_tag(data, code, value):
    changed = bytearray(data)
    count = unpack_from("<H", data, 8)[0]
    for position in range(10, 10 + count * 12, 12):
        tag, _, items, _ = unpack_from("<HHII", data, position)
        if tag == code and items == 1:
            pack_into("<I", changed, position + 8, value)
            return bytes(changed)
    raise ValueError(f"missing scalar tag {code}")


def corpus_files():
    small, pixels = gray_tiff(13, 11, 4)
    malformed = small[:4] + pack("<I", 4) + small[8:]
    oversized = change_tag(change_tag(small, 256, 0xFFFFFFFF), 257, 0xFFFFFFFF)
    benchmark, benchmark_pixels = gray_tiff(1025, 769, 32)
    return {
        "gray.tif": small,
        "gray.raw": pixels,
        "truncated.tif": small[:-1],
        "malformed.tif": malformed,
        "unsupported.tif": change_tag(small, 284, 2),
        "oversized.tif": oversized,
        "benchmark.tif": benchmark,
        "benchmark.raw": benchmark_pixels,
    }


def generate(output):
    files = corpus_files()
    hashes = "".join(f"{hashlib.sha256(data).hexdigest()}  {name}\n"
                     for name, data in sorted(files.items()))
    assert hashes == Path(__file__).with_name("corpus.sha256").read_text()
    output.mkdir()
    for name, data in files.items():
        (output / name).write_bytes(data)
    (output / "corpus.sha256").write_text(hashes)
    print(f"generated {len(files)} hash-checked fixtures")


def verify(corpus, encoded):
    data = encoded.read_bytes()
    magic, version, directory = unpack_from("<2sHI", data)
    assert (magic, version) == (b"II", 42)
    count = unpack_from("<H", data, directory)[0]
    fields = {}
    for entry in range(count):
        tag, kind, items, value = unpack_from("<HHII", data, directory + 2 + 12 * entry)
        assert tag not in fields
        fields[tag] = kind, items, value
    for tag, expected in ((256, 13), (257, 11), (258, 8), (259, 1),
                          (262, 1), (277, 1), (278, 4), (284, 1)):
        assert fields[tag][1:] == (1, expected)
    tables = []
    for tag in (273, 279):
        kind, items, position = fields[tag]
        assert (kind, items) == (4, 3)
        tables.append(unpack_from("<III", data, position))
    offsets, counts = tables
    assert counts == (52, 52, 39)
    pixels = b"".join(data[offset:offset + size] for offset, size in zip(offsets, counts))
    assert pixels == (corpus / "gray.raw").read_bytes()
    print("independent directory and strip-byte oracle passed")


if __name__ == "__main__":
    if sys.argv[1] == "generate":
        generate(Path(sys.argv[2]))
    elif sys.argv[1] == "verify":
        verify(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        raise SystemExit("use generate or verify")
