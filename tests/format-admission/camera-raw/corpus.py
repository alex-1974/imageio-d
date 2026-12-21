#!/usr/bin/env python3
"""Verify camera inputs by provenance, and compare native mosaics through LibRaw."""

from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import sys
import time
from urllib.error import URLError
from urllib.request import Request, urlopen

import numpy as np
import rawpy
import tifffile

ROOT = Path(__file__).parent
FILES = ("canon-a410.dng", "nikon12.nef", "nikon14.nef", "synthetic.dng")


def acquire(fixture, destination):
    cached = os.getenv("IMAGEIO_CAMERA_FIXTURES")
    if cached:
        source = Path(cached) / destination.name
        assert source.stat().st_size == fixture["bytes"]
        shutil.copyfile(source, destination)
    else:
        request = Request(fixture["source"], headers={"User-Agent": "imageio-d camera-raw admission"})
        for attempt in range(3):
            try:
                with urlopen(request, timeout=30) as response:
                    data = response.read(fixture["bytes"] + 1)
                break
            except (OSError, URLError):
                if attempt == 2:
                    raise
                time.sleep(2 ** attempt)
        destination.write_bytes(data)
    assert destination.stat().st_size == fixture["bytes"], destination
    with destination.open("rb") as stream:
        assert sha256(stream.read()).hexdigest() == fixture["sha256"], destination
    print(f"{destination.name} catalog {fixture['catalog_id']} {fixture['license']} {fixture['sha256']}")


def native_pixels(path):
    with rawpy.imread(str(path)) as image:
        raw = image.raw_image
        assert raw.ndim == 2 and raw.dtype == np.uint16
        # LibRaw's CFA origin is the visible image. Map it back to the stored array.
        source_pattern = np.roll(image.raw_pattern, (image.sizes.top_margin, image.sizes.left_margin), axis=(0, 1))
        pattern = bytes(image.color_desc[index] for index in source_pattern.flat)
        return raw.copy(), pattern.decode("ascii"), image.black_level_per_channel, image.white_level


def sensor_page(document):
    root = document.pages[0]
    return next(page for page in [root, *list(root.pages or [])] if page.photometric == 32803)


def synthetic(directory):
    """External big-endian UInt16 reference with a short fourth strip."""
    yy, xx = np.indices((49, 65))
    pixels = ((xx * 17 + yy * 43) % 1024).astype(np.uint16)
    with tifffile.TiffFile(directory / "camera" / "canon-a410.dng") as document:
        camera = document.pages[0].tags
        extra = [
            (274, "H", 1, 6, False),                 # Orientation.
            (33421, "H", 2, (2, 2), False),
            (33422, "B", 4, (0, 1, 1, 2), False),
            (50706, "B", 4, (1, 3, 0, 0), False),
            (50707, "B", 4, (1, 1, 0, 0), False),
            (50708, "s", 0, camera[50708].value, False),
            (50713, "H", 2, (1, 1), False),
            (50714, "2I", 1, (31, 1), False),
            (50717, "I", 1, 1023, False),
            (50719, "I", 2, (1, 1), False),
            (50720, "I", 2, (61, 45), False),
            (50721, "2i", 9, camera[50721].value, False),
            (50728, "2I", 3, camera[50728].value, False),
            (50778, "H", 1, camera[50778].value, False),
            (50829, "I", 4, (2, 2, 48, 64), False),
        ]
    tifffile.imwrite(directory / "camera" / "synthetic.dng", pixels, photometric=32803,
                     rowsperstrip=14, byteorder=">", metadata=None, software=False, extratags=extra)


def generate(directory):
    directory.mkdir()
    cameras = directory / "camera"
    cameras.mkdir()
    fixtures = json.loads((ROOT / "fixtures.json").read_text())
    for fixture in fixtures:
        acquire(fixture, cameras / fixture["filename"])
    # The receipt retains exact camera provenance even when large originals are omitted from uploads.
    (directory / "fixtures.json").write_text((ROOT / "fixtures.json").read_text())
    synthetic(directory)
    with tifffile.TiffFile(cameras / "blackmagic.dng") as doc:
        page = sensor_page(doc)
        assert page.compression == 7 and page.is_tiled and 50712 in page.tags
        print("Blackmagic 12-bit tiled JPEG with linearization: positive variant identification, native probe deferred")

    for name in FILES:
        path = cameras / name
        raw, pattern, black, white = native_pixels(path)
        with tifffile.TiffFile(path) as doc:
            page = sensor_page(doc)
            assert raw.shape == (page.imagelength, page.imagewidth)
            assert pattern == "".join("RGB"[index] for index in page.tags[33422].value)
            if name in ("canon-a410.dng", "synthetic.dng"):
                assert black == [31] * 4 and white == 1023
            if name == "nikon14.nef":
                assert all(size % (raw.shape[1] * 2) == 0 for size in page.databytecounts)
        words = raw.astype("<u2", copy=False).tobytes()
        checksum = sha256(words).hexdigest()
        (directory / (name + ".sha256")).write_text(checksum + "\n")
        print(f"{name}: {raw.shape[1]}x{raw.shape[0]} CFA {pattern}, "
              f"stored precision {page.bitspersample}, oracle black {black}, white {white}, native SHA-256 {checksum}")


def compare_rationals(source_tag, written_tag):
    def pairs(tag):
        values = tag.value if isinstance(tag.value, tuple) else (tag.value,)
        if tag.dtype in (5, 10):
            return list(zip(values[::2], values[1::2]))
        return [(value, 1) for value in values]

    first, second = pairs(source_tag), pairs(written_tag)
    assert len(first) == len(second)
    assert all(n1 * d2 == n2 * d1 for (n1, d1), (n2, d2) in zip(first, second))


def verify(directory, path):
    for name, output in (("canon-a410.dng", path), ("synthetic.dng", path.with_suffix(".synthetic"))):
        source = directory / "camera" / name
        expected, expected_cfa, expected_black, expected_white = native_pixels(source)
        decoded, cfa, black, white = native_pixels(output)
        assert cfa == expected_cfa and black == expected_black and white == expected_white
        assert np.array_equal(decoded, expected), name
        with tifffile.TiffFile(output) as target, tifffile.TiffFile(source) as original:
            page = target.pages[0]
            raw = sensor_page(original)
            assert target.byteorder == "<" and page.bitspersample == 16 and page.compression == 1
            assert np.array_equal(page.asarray(), expected)
            for tag in (33421, 33422, 50717, 50829):
                assert page.tags[tag].value == raw.tags[tag].value, (name, tag)
            for tag in (50714, 50719, 50720):
                compare_rationals(raw.tags[tag], page.tags[tag])
            for tag in (274, 50708, 50721, 50728, 50778):
                assert page.tags[tag].value == original.pages[0].tags[tag].value, (name, tag)
            assert 330 not in page.tags
        print(f"{name}: LibRaw and tifffile reopened exact DNG samples and matched declared metadata")


if __name__ == "__main__":
    assert rawpy.libraw_version == (0, 22, 2)
    print(f"rawpy {rawpy.__version__}, LibRaw {rawpy.libraw_version}; tifffile {tifffile.__version__}")
    if sys.argv[1] == "generate":
        generate(Path(sys.argv[2]))
    elif sys.argv[1] == "verify":
        verify(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        sys.exit(2)
