#!/usr/bin/env python3
"""Independent WebP pixel oracle and small, explicit RIFF and VP8L fixtures."""

from hashlib import sha256
from io import BytesIO
from pathlib import Path
import random
import struct
import sys

from PIL import Image, features

WIDTH, HEIGHT = 37, 17
BENCH_WIDTH, BENCH_HEIGHT = 257, 193


def chunk(tag, payload):
    return tag + struct.pack("<I", len(payload)) + payload + b"\0" * (len(payload) & 1)


def riff(*chunks):
    body = b"WEBP" + b"".join(chunks)
    return b"RIFF" + struct.pack("<I", len(body)) + body


def vp8l(bits, width, height):
    return riff(chunk(b"VP8L", b"/" + struct.pack("<I", (width - 1) | ((height - 1) << 14)) + bits))


def encode(raw, width, height, lossless=True, **kwargs):
    output = BytesIO()
    Image.frombytes("RGBA", (width, height), raw).save(
        output, format="WEBP", lossless=lossless, method=1, exact=True, **kwargs)
    return output.getvalue()


def pixels(data, width, height):
    with Image.open(BytesIO(data), formats=["WEBP"]) as image:
        assert image.size == (width, height)
        return image.convert("RGBA").tobytes()


def opaque(seed):
    rgb = random.Random(seed).randbytes(WIDTH * HEIGHT * 3)
    return b"".join(rgb[i:i + 3] + b"\xff" for i in range(0, len(rgb), 3))


def copy_image(distance_symbol, extra_distance=()):
    """Two green symbols, one literal and one length-9 copy. One pixel precedes the copy."""
    fields = [(0, 3), (0, 1), (0, 4)]
    # The length alphabet uses canonical codes 0 for 1, 1 for 18.
    fields += [(0, 3), (1, 3), (0, 3), (1, 3), (1, 1), (1, 3), (2, 4)]
    fields += [(0, 1), (1, 1), (127, 7), (1, 1), (112, 7), (0, 1)]

    def singleton(value):
        return [(1, 1), (0, 1), (int(value > 1), 1), (value, 8 if value > 1 else 1)]

    fields += singleton(17) + singleton(123) + singleton(255) + singleton(distance_symbol)
    fields += [(0, 1), (1, 1), (0, 2)] + list(extra_distance)
    value = shift = 0
    for field, width in fields:
        assert field < 1 << width
        value |= field << shift
        shift += width
    return vp8l(value.to_bytes((shift + 7) // 8, "little"), 5, 2)


def generate(directory):
    directory.mkdir()
    random_rgba = random.Random(1).randbytes(WIDTH * HEIGHT * 4)
    green_rgba = random.Random(0).randbytes(WIDTH * HEIGHT * 4)
    high_entropy = random.Random(30144).randbytes(BENCH_WIDTH * BENCH_HEIGHT * 4)
    for name, raw, width, height, mask, prefix in (
        ("rgba", random_rgba, WIDTH, HEIGHT, 7, 0),
        ("green", green_rgba, WIDTH, HEIGHT, 63, 5),
        ("bench", high_entropy, BENCH_WIDTH, BENCH_HEIGHT, 63, 5),
    ):
        data = encode(raw, width, height)
        assert data[12:16] == b"VP8L" and data[25] & mask == prefix, name
        assert pixels(data, width, height) == raw
        (directory / (name + ".webp")).write_bytes(data)
        (directory / (name + ".raw")).write_bytes(raw)
    (directory / "opaque.raw").write_bytes(opaque(7))
    gradient = bytes(c for y in range(BENCH_HEIGHT) for x in range(BENCH_WIDTH)
                     for c in (x & 255, y & 255, (x + y) & 255, 255))
    (directory / "gradient.raw").write_bytes(gradient)
    constant_alpha = bytes(c if i % 4 != 3 else 0 for i, c in enumerate(random_rgba))
    (directory / "transparent.raw").write_bytes(constant_alpha)

    for name, data in [("near", copy_image(1)), ("linear", copy_image(13, [(24, 5)]))]:
        expected = bytes((17, 0, 123, 255)) * 10
        assert pixels(data, 5, 2) == expected
        (directory / (name + ".raw")).write_bytes(expected)
        (directory / (name + ".webp")).write_bytes(data)
    (directory / "copy-before-start.webp").write_bytes(copy_image(0))

    color = bytes((14, 64, 192, 255)) * (WIDTH * HEIGHT)
    indexed = encode(color, WIDTH, HEIGHT)
    assert indexed[25] & 7 == 7
    (directory / "indexed.webp").write_bytes(indexed)
    lossy = encode(opaque(3), WIDTH, HEIGHT, lossless=False)
    assert lossy[12:16] == b"VP8 "
    (directory / "lossy.webp").write_bytes(lossy)
    lossy_alpha = encode(random_rgba, WIDTH, HEIGHT, lossless=False)
    assert lossy_alpha[12:16] == b"VP8X" and lossy_alpha[30:34] == b"ALPH"
    (directory / "lossy-alpha.webp").write_bytes(lossy_alpha)

    exif = b"Exif\0\0II*\0\x08\0\0\0\0\0\0\0\0\0"
    xmp = b"<x:xmpmeta xmlns:x='adobe:ns:meta/'/>"
    with Image.open(BytesIO(encode(opaque(3), WIDTH, HEIGHT))) as source:
        output = BytesIO()
        source.save(output, format="WEBP", lossless=True, method=1,
                    icc_profile=b"profile envelope", exif=exif, xmp=xmp)
    (directory / "metadata.webp").write_bytes(output.getvalue())

    first = Image.frombytes("RGBA", (WIDTH, HEIGHT), random_rgba)
    second = Image.frombytes("RGBA", (WIDTH, HEIGHT), green_rgba)
    output = BytesIO()
    first.save(output, format="WEBP", save_all=True, append_images=[second],
               duration=[125, 250], loop=2, lossless=True)
    (directory / "animation.webp").write_bytes(output.getvalue())
    manifest = Path(__file__).with_name("corpus.sha256").read_text().splitlines()
    actual = [f"{sha256(path.read_bytes()).hexdigest()}  {path.name}"
              for path in sorted(directory.iterdir())]
    assert actual == manifest, "fixture digests differ from the committed corpus"
    print(f"Pillow libwebp {features.version_module('webp')}; independent inputs "
          f"{WIDTH}x{HEIGHT}, {BENCH_WIDTH}x{BENCH_HEIGHT} and explicit LZ77 cases")


def verify(directory, encoded):
    for name, path in (("rgba", encoded), ("opaque", encoded.with_suffix(".opaque")),
                       ("transparent", encoded.with_suffix(".transparent"))):
        data = path.read_bytes()
        assert data[12:16] == b"VP8L"
        assert pixels(data, WIDTH, HEIGHT) == (directory / (name + ".raw")).read_bytes(), name
        print(f"libwebp reopened {name} exactly ({len(data)} bytes)")
    gradient = (directory / "gradient.raw").read_bytes()
    literal = encoded.with_suffix(".gradient").read_bytes()
    assert pixels(literal, BENCH_WIDTH, BENCH_HEIGHT) == gradient
    print(f"literal encoder {BENCH_WIDTH}x{BENCH_HEIGHT} opaque gradient {len(literal)} bytes")
    print(f"libwebp {BENCH_WIDTH}x{BENCH_HEIGHT} opaque gradient "
          f"{len(encode(gradient, BENCH_WIDTH, BENCH_HEIGHT))} bytes; "
          f"RGBA noise {(directory / 'bench.webp').stat().st_size} bytes")


if __name__ == "__main__":
    assert features.version_module("webp") == "1.6.0", "oracle requires libwebp 1.6.0"
    if sys.argv[1] == "generate":
        generate(Path(sys.argv[2]))
    elif sys.argv[1] == "verify":
        verify(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        sys.exit(2)
