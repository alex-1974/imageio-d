#!/usr/bin/env python3
"""Independent byte-layout generator and output oracle for BMP, DIB and TGA."""

from hashlib import sha256
from pathlib import Path
import struct
import sys

WIDTH, HEIGHT = 5, 3
LARGE_WIDTH, LARGE_HEIGHT = 1025, 769
SIGNATURE = b"TRUEVISION-XFILE.\0"


def samples(width, height, components):
    return bytes((x * 37 + y * 61 + c * 83 + 19) & 255
                 for y in range(height) for x in range(width)
                 for c in range(components))


def bmp_pixels(raw, width, height, bits, top, padding=0, unused=0):
    return b"".join(row + bytes([padding]) * ((-len(row)) % 4) for row in
                    rows(raw, width, height, 3, bits, top, False, unused))


def rows(raw, width, height, components, bits, top, right, unused=0):
    y_order = range(height) if top else reversed(range(height))
    x_order = range(width) if not right else range(width - 1, -1, -1)
    for y in y_order:
        row = bytearray()
        for x in x_order:
            index = (y * width + x) * components
            pixel = raw[index:index + components]
            if components == 1:
                row.extend(pixel)
            else:
                row.extend(pixel[:3][::-1])
                if bits == 32:
                    row.append(pixel[3] if components == 4 else unused)
        yield bytes(row)


def windows_bitmap(raw, width, height, bits, top, dib, gap=b"", padding=0, unused=0):
    payload = bmp_pixels(raw, width, height, bits, top, padding, unused)
    info = struct.pack("<IiiHHIIiiII", 40, width, -height if top else height,
                       1, bits, 0, len(payload), 0, 0, 0, 0)
    if dib:
        return info + payload
    start = 14 + len(info) + len(gap)
    return struct.pack("<2sIHHI", b"BM", start + len(payload), 0, 0, start) + info + gap + payload


def targa(raw, width, height, components, bits, top, right,
          image_id=b"", version_two=False, alpha=None, unused=0):
    attributes = 8 if components == 4 else 0
    descriptor = (int(top) << 5) | (int(right) << 4) | attributes
    header = struct.pack("<BBBHHBHHHHBB", len(image_id), 0, 3 if components == 1 else 2,
                         0, 0, 0, 0, 0, width, height, bits, descriptor)
    data = header + image_id + b"".join(rows(raw, width, height, components, bits, top, right, unused))
    if not version_two:
        return data
    extension_offset = len(data) if alpha is not None else 0
    extension = struct.pack("<H", 495) + bytes(492) + bytes([alpha]) if alpha is not None else b""
    return data + extension + struct.pack("<II", extension_offset, 0) + SIGNATURE


def changed(data, offset, layout, value):
    output = bytearray(data)
    struct.pack_into(layout, output, offset, value)
    return output


def bitmaps():
    for dib in (False, True):
        for bits in (24, 32):
            for top in (False, True):
                suffix = "dib" if dib else "bmp"
                name = f"bmp-{bits}-{'top' if top else 'bottom'}.{suffix}"
                yield name, bits, top, dib


def targas():
    for name, components, bits in (("gray", 1, 8), ("rgb", 3, 24),
                                    ("bgrx", 3, 32), ("rgba", 4, 32)):
        for top in (False, True):
            for right in (False, True):
                yield (f"tga-{name}-{'top' if top else 'bottom'}-{'right' if right else 'left'}.tga",
                       components, bits, top, right)


def fixtures():
    gray, rgb, rgba = (samples(WIDTH, HEIGHT, c) for c in (1, 3, 4))
    result = {"gray.raw": gray, "rgb.raw": rgb, "rgba.raw": rgba}
    for name, bits, top, dib in bitmaps():
        result[name] = windows_bitmap(rgb, WIDTH, HEIGHT, bits, top, dib,
                                      gap=b"gap", padding=0xE2, unused=0x7B)
    for name, channels, bits, top, right in targas():
        raw = {1: gray, 3: rgb, 4: rgba}[channels]
        result[name] = targa(raw, WIDTH, HEIGHT, channels, bits, top, right, b"TGA ID!",
                             version_two=channels == 4, alpha=3 if channels == 4 else None,
                             unused=0x6E)
    bmp = result["bmp-24-bottom.bmp"]
    result.update({
        "bmp-truncated.bmp": bmp[:-1],
        "bmp-overlapping-offset.bmp": changed(bmp, 10, "<I", 40),
        "bmp-past-end.bmp": changed(changed(bmp, 2, "<I", 0), 10, "<I", 0xFFFFFFFF),
        "bmp-invalid-size.bmp": changed(bmp, 2, "<I", 56),
        "bmp-invalid-image-size.bmp": changed(bmp, 34, "<I", 1),
        "bmp-invalid-planes.bmp": changed(bmp, 26, "<H", 2),
        "bmp-huge.bmp": changed(changed(changed(changed(bmp, 2, "<I", 0), 34, "<I", 0),
                                        18, "<i", 0x7FFFFFFF), 22, "<i", 0x7FFFFFFF),
        "bmp-invalid-height.bmp": changed(bmp, 22, "<i", -0x80000000),
        "bmp-zero-width.bmp": changed(bmp, 18, "<i", 0),
        "bmp-bitfields.bmp": changed(bmp, 30, "<I", 3),
        "bmp-rle.bmp": changed(bmp, 30, "<I", 1),
        "bmp-new-header.bmp": changed(bmp, 14, "<I", 124),
        "dib-palette.dib": changed(result["bmp-24-top.dib"], 32, "<I", 2),
        "dib-core.dib": changed(result["bmp-24-top.dib"], 0, "<I", 12),
        "dib-short.dib": result["bmp-24-top.dib"][:39],
        "bmp-zero-sizes.bmp": changed(changed(bmp, 2, "<I", 0), 34, "<I", 0),
    })
    tga = result["tga-rgb-top-left.tga"]
    alpha = result["tga-rgba-top-left.tga"]
    result.update({
        "tga-truncated.tga": tga[:-1],
        "tga-short-id.tga": changed(tga, 0, "B", 255),
        "tga-invalid-width.tga": changed(tga, 12, "<H", 0),
        "tga-huge.tga": changed(changed(tga, 12, "<H", 0xFFFF), 14, "<H", 0xFFFF),
        "tga-rle.tga": changed(tga, 2, "B", 10),
        "tga-indexed.tga": changed(changed(tga, 1, "B", 1), 2, "B", 1),
        "tga-interleaved.tga": changed(tga, 17, "B", 0x60),
        "tga-bad-attributes.tga": changed(tga, 17, "B", 0x28),
        "tga-overlapping-extension.tga": changed(alpha, len(alpha) - 26, "<I", 20),
        "tga-past-end-extension.tga": changed(alpha, len(alpha) - 26, "<I", 0xFFFFFFFF),
        "tga-past-end-developer.tga": changed(alpha, len(alpha) - 22, "<I", 0xFFFFFFFF),
        "tga-small-extension.tga": changed(alpha, 18 + 7 + len(rgba), "<H", 2),
        "tga-unknown-alpha-type.tga": changed(alpha, len(alpha) - 27, "B", 5),
        "tga-associated.tga": changed(alpha, len(alpha) - 27, "B", 4),
        "tga-undefined.tga": changed(alpha, len(alpha) - 27, "B", 2),
        "tga-ignored.tga": changed(alpha, len(alpha) - 27, "B", 1),
        "tga-legacy-alpha.tga": targa(rgba, WIDTH, HEIGHT, 4, 32, True, False),
    })
    large = samples(LARGE_WIDTH, LARGE_HEIGHT, 3)
    result["large.raw"] = large
    result["large.bmp"] = windows_bitmap(large, LARGE_WIDTH, LARGE_HEIGHT, 24, False, False)
    result["large.tga"] = targa(large, LARGE_WIDTH, LARGE_HEIGHT, 3, 24, True, False)
    return result


def generate(directory):
    corpus = fixtures()
    checksums = "".join(f"{sha256(data).hexdigest()}  {name}\n"
                        for name, data in sorted(corpus.items()))
    if checksums != Path(__file__).with_name("corpus.sha256").read_text():
        raise ValueError("the independently generated fixtures differ from the committed manifest")
    directory.mkdir(parents=True, exist_ok=True)
    for name, data in corpus.items():
        (directory / name).write_bytes(data)


def outputs(corpus):
    rgb = (corpus / "rgb.raw").read_bytes()
    for name, bits, top, dib in bitmaps():
        expected = windows_bitmap(rgb, WIDTH, HEIGHT, bits, top, dib)
        yield name, expected, rgb, "RGB"
    for name, channels, bits, top, right in targas():
        raw = (corpus / {1: "gray.raw", 3: "rgb.raw", 4: "rgba.raw"}[channels]).read_bytes()
        expected = targa(raw, WIDTH, HEIGHT, channels, bits, top, right,
                         version_two=True, alpha=3 if channels == 4 else None)
        yield name, expected, raw, {1: "L", 3: "RGB", 4: "RGBA"}[channels]


def verify(corpus, output, use_pillow=False):
    # The driver hashes the first writer output. All other outputs are siblings.
    if use_pillow:
        import PIL
        from PIL import Image

        print(f"Pillow {PIL.__version__}")
    for index, (name, expected, raw, mode) in enumerate(outputs(corpus)):
        path = output.parent / name
        actual = path.read_bytes()
        if actual != expected:
            raise ValueError(f"{name}: independent byte-layout comparison failed")
        if index == 0 and output.read_bytes() != actual:
            raise ValueError("driver digest target differs from the canonical BMP")
        if use_pillow:
            with Image.open(path) as image:
                if image.size != (WIDTH, HEIGHT) or image.convert(mode).tobytes() != raw:
                    raise ValueError(f"{name}: independent consumer sample comparison failed")
        print(f"{name}: encoded bytes match" + ("; Pillow samples match" if use_pillow else ""))


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    if command == "generate" and len(args) == 1:
        generate(Path(args[0]))
    elif command in ("verify", "verify-pillow") and len(args) == 2:
        verify(*map(Path, args), use_pillow=command == "verify-pillow")
    else:
        sys.exit("use generate DIRECTORY or verify/verify-pillow CORPUS ENCODED")
