#!/usr/bin/env python3
"""Independent fixtures and writer oracles for the raw Netpbm and QOI gate."""

from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import sys

W, H = 13, 6
LARGE_W, LARGE_H = 1025, 769
MARKER = b"\0" * 7 + b"\1"
PNM_CASES = (
    ("bitmap", "pbm", 4, 1, 1),
    ("gray8", "pgm", 5, 55, 1),
    ("gray16", "pgm", 5, 256, 1),
    ("rgb8", "ppm", 6, 255, 3),
    ("rgb16", "ppm", 6, 1023, 3),
    ("rgb16full", "ppm", 6, 65535, 3),
)


def bitmap(width, height):
    return [int((x + 2 * y) % 5 in (0, 3)) for y in range(height) for x in range(width)]


def binary_bitmap(values, width, height, padding):
    rows = bytearray()
    for y in range(height):
        row = list(values[y * width:(y + 1) * width])
        row += [padding] * ((-width) % 8)
        rows.extend(sum(row[i + n] << (7 - n) for n in range(8)) for i in range(0, len(row), 8))
    return bytes(rows)


def pnm_header(magic, width, height, maximum, comments=False):
    if comments:
        fields = f"P{magic}\n# comparison input\r\n{width}\t# width\n{height}"
        if magic != 4:
            fields += f"\v{maximum}"
        return (fields + "# delimiter comment\n").encode()
    header = f"P{magic}\n{width} {height}\n"
    if magic != 4:
        header += f"{maximum}\n"
    return header.encode()


def pnm_samples(magic, maximum, channels, width, height):
    if magic == 4:
        return bitmap(width, height)
    values = [(x * 29 + y * 57 + c * 83) % (maximum + 1)
              for y in range(height) for x in range(width) for c in range(channels)]
    # A P5/P6 raster can begin with '#' or LF.
    values[0] = 35 if maximum < 256 else 10
    values[-1] = maximum
    return values


def native_values(values, magic, width, height, maximum, padding=0):
    if magic == 4:
        return binary_bitmap(values, width, height, padding)
    if maximum < 256:
        return bytes(values)
    return struct.pack(f">{len(values)}H", *values)


def qoi_file(width, height, channels, space, payload):
    return struct.pack(">4sIIBB", b"qoif", width, height, channels, space) + payload + MARKER


def qoi_fixture(channels, space):
    black = (0, 0, 0, 255)
    rgb = (35, 10, 200, 255)
    other = (19, 23, 29, 77 if channels == 4 else 255)
    luma = (68, 41, 238, 255)
    payload = (bytes([0xFD, 0xC0, 0x40, 0x9F, 0x88, 0xFE, *rgb[:3]])
               + (bytes([0xFF, *other]) if channels == 4 else bytes([0xFE, *other[:3]]))
               + bytes([8, 0xBF, 0xAF, 0xC8]))
    pixels = ([black] * 63 + [(254, 254, 254, 255), (253, 253, 253, 255), rgb, other, rgb]
              + [luma] * 10)
    assert len(pixels) == W * H
    native = bytes(value for pixel in pixels for value in pixel[:channels])
    return qoi_file(W, H, channels, space, payload), native


def qoi_decode(data):
    """Small independent oracle, organised by reconstructing whole packet runs."""
    magic, width, height, channels, color_space = struct.unpack_from(">4sIIBB", data)
    assert magic == b"qoif" and data.endswith(MARKER) and 3 <= channels <= 4
    pos = 14
    cache = [(0, 0, 0, 0)] * 64
    pixel = (0, 0, 0, 255)
    result = bytearray()
    ops = set()
    while pos < len(data) - len(MARKER):
        op = data[pos]
        pos += 1
        repeat = 1
        if op in (254, 255):
            length = op - 251
            pixel = (*data[pos:pos + length], *pixel[length:])
            pos += length
            ops.add("rgba" if length == 4 else "rgb")
        elif op < 64:
            pixel = cache[op]
            ops.add("index")
        elif op < 192:
            if op < 128:
                deltas = tuple(((op >> shift) & 3) - 2 for shift in (4, 2, 0))
                ops.add("diff")
            else:
                extra = data[pos]
                pos += 1
                green = (op & 63) - 32
                deltas = (green + (extra >> 4) - 8, green, green + (extra & 15) - 8)
                ops.add("luma")
            pixel = tuple((channel + delta) % 256 for channel, delta in zip(pixel, deltas)) + (pixel[3],)
        else:
            repeat = op - 191
            ops.add("run")
        cache[sum(channel * weight for channel, weight in zip(pixel, (3, 5, 7, 11))) % 64] = pixel
        result.extend(bytes(pixel[:channels]) * repeat)
    assert pos == len(data) - len(MARKER) and len(result) == width * height * channels
    return (width, height, channels, color_space), bytes(result), ops


def fixtures():
    inputs = {}
    for name, ext, magic, maximum, channels in PNM_CASES:
        values = pnm_samples(magic, maximum, channels, W, H)
        inputs[f"{name}.{ext}"] = (pnm_header(magic, W, H, maximum, comments=True)
                                   + native_values(values, magic, W, H, maximum, padding=1))
        inputs[f"{name}.raw"] = native_values(values, magic, W, H, maximum)
    for channels in (3, 4):
        for space in (0, 1):
            encoded, native = qoi_fixture(channels, space)
            assert qoi_decode(encoded)[1] == native
            inputs[f"color-{channels}-{space}.qoi"] = encoded
            inputs[f"color-{channels}-{space}.raw"] = native

    inputs.update({
        "hash-pixel.pgm": b"P5\r\n1 1\n55\n#",
        "lf-pixel.pgm": b"P5\n1 1\n55\r\n",
        "bad-number.ppm": b"P6\n+13 1\n255\n",
        "overflow.ppm": b"P6\n4294967296 1\n255\n",
        "huge.ppm": b"P6\n4294967295 4294967295\n65535\n",
        "bad-maxval.pgm": b"P5\n1 1\n65536\n\0",
        "bad-sample8.pgm": b"P5\n1 1\n55\n\x38",
        "bad-sample16.ppm": b"P6\n1 1\n256\n\x01\x01\0\0\0\0",
        "short.ppm": inputs["rgb16.ppm"][:-1],
        "short-comment.pgm": b"P5\n1 1\n255# no delim",
        "trailing.pbm": inputs["bitmap.pbm"] * 2,
        "plain.pbm": b"P1\n1 1\n0\n",
        "plain.pgm": b"P2\n1 1\n15\n0\n",
        "plain.ppm": b"P3\n1 1\n15\n0 0 0\n",
        "pam.pam": b"P7\nWIDTH 1\nHEIGHT 1\nDEPTH 1\nMAXVAL 255\nENDHDR\n\0",
        "bad-channel.qoi": qoi_file(1, 1, 2, 0, b"\xc0"),
        "bad-space.qoi": qoi_file(1, 1, 3, 2, b"\xc0"),
        "zero-dimension.qoi": qoi_file(0, 1, 3, 0, b"\xc0"),
        "huge.qoi": qoi_file(0xFFFFFFFF, 0xFFFFFFFF, 4, 0, b"\xc0"),
        "bad-footer.qoi": qoi_file(1, 1, 3, 0, b"\xc0")[:-1] + b"\x02",
        "trailing.qoi": qoi_file(1, 1, 3, 0, b"\xc0\xc0"),
        "long-run.qoi": qoi_file(1, 1, 3, 0, b"\xc1"),
        "short-rgba.qoi": qoi_file(1, 1, 4, 0, b"\xff\x01\x02\x03"),
        "short-luma.qoi": qoi_file(1, 1, 3, 0, b"\x80"),
    })
    large = bytes((x // 8 + y + channel * 83) & 255
                  for y in range(LARGE_H) for x in range(LARGE_W) for channel in range(3))
    inputs["large.raw"] = large
    inputs["large.ppm"] = pnm_header(6, LARGE_W, LARGE_H, 255) + large
    # A reference input using only full RGB packets, separate from the writer under test.
    payload = bytearray()
    for index in range(0, len(large), 3):
        payload.extend(b"\xfe" + large[index:index + 3])
    inputs["large.qoi"] = qoi_file(LARGE_W, LARGE_H, 3, 0, payload)
    return inputs


def generate(directory):
    corpus = fixtures()
    checksums = "".join(f"{sha256(data).hexdigest()}  {name}\n"
                        for name, data in sorted(corpus.items()))
    if checksums != Path(__file__).with_name("corpus.sha256").read_text():
        raise ValueError("fixture checksums differ from the committed manifest")
    directory.mkdir(parents=True, exist_ok=True)
    for name, data in corpus.items():
        (directory / name).write_bytes(data)


def verify(corpus, output, external=False):
    if external:
        subprocess.run(["pamfile", "-version"], check=True)
        subprocess.run(["magick", "-version"], check=True)
    for name, ext, magic, maximum, channels in PNM_CASES:
        path = output.parent / f"{name}.{ext}"
        values = pnm_samples(magic, maximum, channels, W, H)
        raw = (corpus / f"{name}.raw").read_bytes()
        assert path.read_bytes() == pnm_header(magic, W, H, maximum) + raw, path
        if magic == 4:
            assert output.read_bytes() == path.read_bytes()
        if external:
            plain = subprocess.check_output(["pnmtoplainpnm", path])
            tokens = [token for line in plain.splitlines()
                      for token in line.partition(b"#")[0].split()]
            assert tokens[0] == f"P{magic - 3}".encode()
            header = [W, H] if magic == 4 else [W, H, maximum]
            end = 1 + len(header)
            assert list(map(int, tokens[1:end])) == header, path
            # Plain PBM permits adjacent digits without token separators.
            samples = [digit - ord("0") for digit in b"".join(tokens[end:])] if magic == 4 else (
                list(map(int, tokens[end:])))
            assert samples == values, path
        print(f"{path.name}: native samples and header match")

    for channels in (3, 4):
        for space in (0, 1):
            name = f"color-{channels}-{space}"
            path = output.parent / f"{name}.qoi"
            raw = (corpus / f"{name}.raw").read_bytes()
            info, decoded, ops = qoi_decode(path.read_bytes())
            assert info == (W, H, channels, space) and decoded == raw, path
            expected_ops = {"run", "rgb", "index", "diff", "luma"}
            if channels == 4:
                expected_ops.add("rgba")
            assert expected_ops <= ops, ops
            if external:
                mode = "rgba" if channels == 4 else "rgb"
                actual = subprocess.check_output(["magick", path, "-depth", "8", mode + ":-"])
                assert actual == raw, path
            print(f"{path.name}: header, native samples and {len(ops)} opcodes match")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    if command == "generate" and len(args) == 1:
        generate(Path(args[0]))
    elif command in ("verify", "verify-external") and len(args) == 2:
        verify(*map(Path, args), external=command == "verify-external")
    else:
        sys.exit("use generate DIRECTORY or verify/verify-external CORPUS ENCODED")
