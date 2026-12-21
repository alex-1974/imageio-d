#!/usr/bin/env python3
"""Independent ICO and ICNS fixtures, exact layout oracle and Pillow reopen check."""

from hashlib import sha256
from pathlib import Path
import struct
import sys
import zlib

PNG = b"\x89PNG\r\n\x1a\n"
ICO = struct.Struct("<BBBBHHII")
DIB = struct.Struct("<IiiHHIIiiII")
DIB_CASES = (("odd4", 17, 13, 4), ("rgb8", 32, 32, 8),
             ("rgba32", 48, 48, 32), ("rgbx32", 24, 24, 32))
ICNS_CASES = ((b"icp4", "png16"), (b"icp5", "png32"), (b"ic11", "retina32"))
PNG_CASES = (("png16", 16, 0), ("png32", 32, 0), ("retina32", 32, 1),
             ("png256", 256, 2), ("png512", 512, 3))


def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))


def rgba(side, salt):
    return bytes(c for y in range(side) for x in range(side)
                 for c in ((19 + x * 17 + salt) & 255, (53 + y * 31 + salt * 13) & 255,
                           (x * 9 + y * 11) & 255, (max(x, y) * 13 + salt * 17) & 255))


def stored_zlib(data):
    """Emit deterministic DEFLATE blocks regardless of the host zlib encoder."""
    result = bytearray(b"\x78\x01")
    for start in range(0, len(data), 65535):
        block = data[start:start + 65535]
        result.append(int(start + len(block) == len(data)))
        result.extend(struct.pack("<HH", len(block), 0xffff - len(block)))
        result.extend(block)
    result.extend(struct.pack(">I", zlib.adler32(data)))
    return bytes(result)


def png(side, raw, extra=b""):
    stride = side * 4
    filtered = b"".join(b"\0" + raw[start:start + stride] for start in range(0, len(raw), stride))
    compressed = stored_zlib(filtered)
    return (PNG + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 6, 0, 0, 0))
            + extra + chunk(b"IDAT", compressed[:5]) + chunk(b"IDAT", compressed[5:])
            + chunk(b"IEND", b""))


def pack(values, bits, width, height, padding=0):
    units = 8 // bits
    rows = bytearray()
    for y in range(height):
        row = list(values[y * width:(y + 1) * width])
        row += [padding] * ((-width) % units)
        rows.extend(sum(row[j + c] << (8 - bits * (c + 1)) for c in range(units))
                    for j in range(0, len(row), units))
    return bytes(rows)


def icon_pixels(name, width, height, bits, dirty_padding=False):
    mask = [(x + y * 2) % 13 == 0 for y in range(height) for x in range(width)]
    mask_rows = pack(mask, 1, width, height, padding=dirty_padding)
    palette = b""
    if bits < 32:
        colors = 13 if bits == 4 else 37
        palette = bytes(c for i in range(colors) for c in (i * 13 & 255, i * 19 & 255, i * 3 & 255))
        values = [0 if masked else (x * 3 + y * 7) % colors
                  for y in range(height) for x, masked in enumerate(mask[y * width:(y + 1) * width])]
        raw = pack(values, bits, width, height, padding=(1 << bits) - 1 if dirty_padding else 0)
    elif name == "rgba32":
        raw = rgba(width, 6)
    else:
        raw = bytes(c for y in range(height)
                    for x, masked in enumerate(mask[y * width:(y + 1) * width])
                    for c in ((0, 0, 0) if masked else (x * 7 & 255, y * 11 & 255, (x + y) * 3 & 255)))
    return raw, palette, mask_rows


def bitmap(name, width, height, bits, dirty_padding=False):
    raw, palette, mask = icon_pixels(name, width, height, bits, dirty_padding)
    count = len(palette) // 3
    table = b"".join(palette[i:i + 3][::-1] + b"\0" for i in range(0, len(palette), 3))
    stride = (width * bits + 7) // 8
    if bits == 32:
        components = 4 if name == "rgba32" else 3
        stored = bytes(c for i in range(0, len(raw), components)
                       for c in (*raw[i:i + 3][::-1], raw[i + 3] if components == 4 else 0))
    else:
        stored = raw

    def aligned_rows(data, size, padding):
        rows = [data[i:i + size] + bytes([padding]) * ((-size) % 4)
                for i in range(0, len(data), size)]
        return b"".join(reversed(rows))

    pixels = aligned_rows(stored, stride, 0xD5 if dirty_padding else 0)
    masked = aligned_rows(mask, (width + 7) // 8, 0xA6 if dirty_padding else 0)
    return (DIB.pack(40, width, height * 2, 1, bits, 0, len(pixels), 0, 0, count, 0)
            + table + pixels + masked)


def ico(entries, reverse=False, gap=b""):
    header = struct.pack("<HHH", 0, 1, len(entries))
    directory = bytearray(len(entries) * ICO.size)
    payloads = bytearray()
    for index in reversed(range(len(entries))) if reverse else range(len(entries)):
        w, h, bits, colors, data = entries[index]
        payloads.extend(gap)
        start = len(header) + len(directory) + len(payloads)
        ICO.pack_into(directory, index * ICO.size, w % 256, h % 256, colors % 256,
                      0, 1, bits, len(data), start)
        payloads.extend(data)
    return header + directory + payloads


def icns(entries):
    body = b"".join(struct.pack(">4sI", tag, len(data) + 8) + data for tag, data in entries)
    return struct.pack(">4sI", b"icns", len(body) + 8) + body


def changed(data, offset, layout, value):
    copy = bytearray(data)
    struct.pack_into(layout, copy, offset, value)
    return copy


def fixtures():
    inputs = {}
    for name, pixels, salt in PNG_CASES:
        raw = rgba(pixels, salt)
        inputs[name + ".raw"] = raw
        inputs[name + ".png"] = png(pixels, raw, chunk(b"tEXt", b"fixture\0native"))
    ico_entries = []
    for case in DIB_CASES:
        name, width, height, bits = case
        raw, palette, mask = icon_pixels(*case)
        inputs[name + ".raw"] = raw
        inputs[name + ".rgb"] = palette
        inputs[name + ".mask"] = mask
        ico_entries.append((width, height, bits, len(palette) // 3, bitmap(*case, dirty_padding=True)))
    ico_entries.append((256, 256, 32, 0, inputs["png256.png"]))
    inputs["mixed.ico"] = ico(ico_entries, reverse=True, gap=b"gap")
    inputs["small.ico"] = ico(ico_entries[:1])
    inputs["unspecified-png.ico"] = changed(ico([(16, 16, 0, 0, inputs["png16.png"])]),
                                            10, "<H", 0)
    icon = inputs["mixed.ico"]
    payload32 = ico_entries[2][-1]
    wrong_index = changed(ico_entries[1][-1], 40 + ico_entries[1][3] * 4, "B", 255)
    bad_height = changed(payload32, 8, "<i", 48)
    masked_missing = payload32[:-((48 + 31) // 32) * 4 * 48]
    legacy_dib = changed(payload32, 14, "<H", 24)
    inputs.update({
        "bad-count.ico": changed(icon, 4, "<H", 0),
        "large-count.ico": changed(icon, 4, "<H", 65535),
        "overlap.ico": changed(icon, 18, "<I", ICO.unpack_from(icon, 6 + 16)[-1]),
        "past-end.ico": changed(icon, 18, "<I", 0xffffffff),
        "in-directory.ico": changed(icon, 18, "<I", 6),
        "reserved.ico": changed(icon, 9, "B", 1),
        "bad-dir-length.ico": changed(icon, 14, "<I", 0xffffffff),
        "truncated.ico": icon[:-1],
        "cur.cur": changed(icon, 2, "<H", 2),
        "bad-index.ico": ico([(32, 32, 8, ico_entries[1][3], wrong_index)]),
        "bad-height.ico": ico([(48, 48, 32, 0, bad_height)]),
        "missing-mask.ico": ico([(48, 48, 32, 0, masked_missing)]),
        "legacy-dib.ico": ico([(48, 48, 24, 0, legacy_dib)]),
        "bad-png-size.ico": ico([(128, 128, 32, 0, inputs["png256.png"])]),
        "bad-png-crc.ico": ico([(16, 16, 32, 0, inputs["png16.png"][:-20]
                                  + bytes([inputs["png16.png"][-20] ^ 1]) + inputs["png16.png"][-19:])]),
        "animated.ico": ico([(16, 16, 32, 0, png(16, inputs["png16.raw"], chunk(b"acTL", b"\0" * 8)))]),
    })

    modern = [(tag, inputs[name + ".png"]) for tag, name in ICNS_CASES]
    # The legacy is32/s8mk pair holds three PackBits-like constant colour
    # planes and one separate alpha mask. It must remain visible as two entries.
    legacy = [(b"is32", bytes([255, 18, 251, 18, 255, 121, 251, 121, 255, 60, 251, 60])),
              (b"s8mk", bytes([255]) * 256), (b"junk", b"opaque")]
    inputs["mixed.icns"] = icns([modern[0], *legacy, *modern[1:],
                                (b"ic07", b"\x00\x00\x00\x0cjP  \x0d\x0a\x87\x0a")])
    inputs["small.icns"] = icns(modern[:1])
    inputs["legacy.icns"] = icns(legacy[:2])
    source = inputs["mixed.icns"]
    inputs.update({
        "short.icns": source[:-1],
        "large-length.icns": changed(source, 4, ">I", 0xffffffff),
        "bad-length.icns": changed(source, 4, ">I", 7),
        "empty.icns": icns([]),
        "small-element.icns": changed(source, 12, ">I", 4),
        "large-element.icns": changed(source, 12, ">I", 0xffffffff),
        "wrong-size.icns": icns([(b"ic11", inputs["png16.png"])]),
        "bench.icns": icns([(b"icp4", inputs["png16.png"]), (b"ic09", inputs["png512.png"])]),
    })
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


def expected_dib_rgba(name, width, height, bits):
    raw, palette, mask = icon_pixels(name, width, height, bits)
    if name == "rgba32":
        return raw
    masked_stride = (width + 7) // 8
    rows = bytearray()
    for y in range(height):
        for x in range(width):
            visible = not (mask[y * masked_stride + x // 8] >> (7 - x % 8) & 1)
            if bits == 4:
                index = raw[y * ((width + 1) // 2) + x // 2]
                index = index & 15 if x % 2 else index >> 4
                rgb = palette[index * 3:index * 3 + 3]
            elif bits == 8:
                index = raw[y * width + x]
                rgb = palette[index * 3:index * 3 + 3]
            else:
                start = (y * width + x) * 3
                rgb = raw[start:start + 3]
            rows.extend(rgb + bytes([255 if visible else 0]))
    return bytes(rows)


def verify(corpus, output, external=False):
    ico_entries = []
    for name, width, height, bits in DIB_CASES:
        palette = (corpus / f"{name}.rgb").read_bytes()
        ico_entries.append((width, height, bits, len(palette) // 3, bitmap(name, width, height, bits)))
    ico_entries.append((256, 256, 32, 0, (corpus / "png256.png").read_bytes()))
    assert output.read_bytes() == ico(ico_entries)
    print("ICO: directory, XOR rows, palettes, AND masks and embedded PNG bytes match")

    icns_out = output.parent / "icons-output.icns"
    assert icns_out.read_bytes() == icns([(tag, (corpus / f"{name}.png").read_bytes())
                                          for tag, name in ICNS_CASES])
    print("ICNS: lengths, chunk types and exact PNG payloads match")
    if external:
        import PIL
        from PIL import IcnsImagePlugin, IcoImagePlugin

        with output.open("rb") as stream:
            decoder = IcoImagePlugin.IcoFile(stream)
            assert decoder.sizes() == {(w, h) for w, h, *_ in ico_entries}
            for name, width, height, bits in DIB_CASES:
                if name != "rgbx32":
                    actual = decoder.getimage((width, height)).convert("RGBA").tobytes()
                    assert actual == expected_dib_rgba(name, width, height, bits), name
            assert decoder.getimage((256, 256)).tobytes() == (corpus / "png256.raw").read_bytes()
        with icns_out.open("rb") as stream:
            decoder = IcnsImagePlugin.IcnsFile(stream)
            for name, size in (("png16", (16, 16, 1)), ("png32", (32, 32, 1)),
                               ("retina32", (16, 16, 2))):
                assert decoder.getimage(size).tobytes() == (corpus / f"{name}.raw").read_bytes(), name
        with (corpus / "legacy.icns").open("rb") as stream:
            legacy = IcnsImagePlugin.IcnsFile(stream).getimage((16, 16, 1))
            assert legacy.tobytes() == bytes([18, 121, 60, 255]) * 256
        print(f"Pillow {PIL.__version__}: reopened ICO indices/alpha/PNG, ICNS scales and legacy source")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    if command == "generate" and len(args) == 1:
        generate(Path(args[0]))
    elif command in ("verify", "verify-external") and len(args) == 2:
        verify(*map(Path, args), external=command == "verify-external")
    else:
        sys.exit("use generate DIRECTORY or verify/verify-external CORPUS ENCODED")
