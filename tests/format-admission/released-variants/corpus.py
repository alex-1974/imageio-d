#!/usr/bin/env python3
"""Independent fixtures and reference measurements for released-format gaps."""

from hashlib import sha256
from io import BytesIO
from pathlib import Path
import statistics
import struct
import sys
import time
import zlib

import numpy as np
from PIL import Image, features, __version__ as pillow_version
from PIL.PngImagePlugin import PngInfo
import tifffile


WIDTH, HEIGHT = 257, 193
KEYWORD, TEXT = "ImageIO", "variant-qualification"
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def png_chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def adam7(pixels):
    """Assemble a small independent fixture directly from the seven sample lattices."""
    height, width, _ = pixels.shape
    passes = ((0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4),
              (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2))
    rows = bytearray()
    for x, y, dx, dy in passes:
        if x < width:
            for row in pixels[y::dy, x::dx]:
                rows += b"\0" + row.tobytes()
    header = struct.pack(">2I5B", width, height, 8, 6, 0, 0, 1)
    return (PNG_MAGIC + png_chunk(b"IHDR", header)
            + png_chunk(b"tEXt", KEYWORD.encode() + b"\0" + TEXT.encode())
            + png_chunk(b"IDAT", zlib.compress(rows, level=0)) + png_chunk(b"IEND", b""))


def reopen(data):
    with Image.open(BytesIO(data)) as image:
        return np.asarray(image).copy(), dict(image.info), image.mode


def encode(image, fmt, **options):
    output = BytesIO()
    image.save(output, format=fmt, **options)
    return output.getvalue()


def jpeg_codes(data):
    """Collect marker codes in the header through the first scan."""
    assert data[:2] == b"\xff\xd8"
    offset = 2
    while offset < len(data):
        assert data[offset] == 255
        marker = data[offset + 1]
        size = int.from_bytes(data[offset + 2:offset + 4], "big")
        assert 2 <= size <= len(data) - offset - 2
        yield marker, data[offset + 4:offset + 2 + size]
        if marker == 0xDA:
            return
        offset += size + 2


def rgba(width, height):
    y, x = np.indices((height, width))
    return np.stack((x * 3, y * 5, x + y * 7, (x ^ y) * 13), axis=-1).astype(np.uint8)


def generate(directory):
    directory.mkdir()
    for width, height, name in ((17, 13, "adam7"), (1, 3, "adam7-tiny")):
        pixels = rgba(width, height)
        encoded = adam7(pixels)
        samples, info, mode = reopen(encoded)
        assert encoded[28] == 1 and mode == "RGBA" and info[KEYWORD] == TEXT
        np.testing.assert_array_equal(samples, pixels, strict=True)
        (directory / (name + ".png")).write_bytes(encoded)

    y, x = np.indices((HEIGHT, WIDTH))
    gray = (32 + (x // 2 + y // 2) % 192 + ((x // 24) ^ (y // 21)) % 16).astype(np.uint8)
    png_pixels = rgba(WIDTH, HEIGHT)
    (directory / "jpeg.gray").write_bytes(gray.tobytes())
    (directory / "png.rgba").write_bytes(png_pixels.tobytes())
    (directory / "baseline.jpg").write_bytes(encode(Image.fromarray(gray), "JPEG", quality=90))
    (directory / "ordinary.png").write_bytes(encode(Image.fromarray(png_pixels), "PNG", compress_level=6))
    exif = Image.Exif()
    exif[274] = 6  # Orientation declaration. Decoded samples remain in stored coordinates.
    (directory / "orientation.exif").write_bytes(exif.tobytes())
    small = Image.fromarray(gray[:29, :37])
    progressive = encode(small, "JPEG", quality=90, progressive=True, exif=exif)
    same_baseline = encode(small, "JPEG", quality=90, exif=exif)
    assert 0xC2 in dict(jpeg_codes(progressive)) and 0xC0 in dict(jpeg_codes(same_baseline))
    prog_samples, prog_meta, mode = reopen(progressive)
    assert mode == "L" and prog_meta["exif"] == exif.tobytes()
    np.testing.assert_array_equal(prog_samples, reopen(same_baseline)[0], strict=True)
    (directory / "progressive.jpg").write_bytes(progressive)

    cmyk_pixels = rgba(37, 29)
    cmyk = encode(Image.frombytes("CMYK", (37, 29), cmyk_pixels.tobytes()),
                  "JPEG", quality=94, exif=exif)
    _, meta, mode = reopen(cmyk)
    assert mode == "CMYK" and meta["adobe_transform"] == 0 and meta["exif"] == exif.tobytes()
    assert dict(jpeg_codes(cmyk))[0xC0][5] == 4
    (directory / "cmyk.jpg").write_bytes(cmyk)

    signed = (32 * x[:13, :17] - 79 * y[:13, :17] - 111).astype(np.int16)
    floating = (signed / 8).astype(np.float32)
    chunky = (signed.astype(np.int32) + 10_000).astype(np.uint16)
    planar = np.stack((chunky, chunky + 100, chunky + 300))
    for name, pixels, flags in (
        ("signed16", signed, {}),
        ("float32", floating, {}),
        ("planar", planar, {"photometric": "rgb", "planarconfig": "separate"}),
    ):
        for big in (False, True):
            path = directory / (name + ("-big.tif" if big else "-classic.tif"))
            tifffile.imwrite(path, pixels, bigtiff=big, byteorder=">", metadata=None, software=False, **flags)
            np.testing.assert_array_equal(tifffile.imread(path), pixels, strict=True)
    for big, name in ((False, "classic"), (True, "big")):
        path = directory / ("subifd-" + name + ".tif")
        with tifffile.TiffWriter(path, bigtiff=big) as writer:
            writer.write(chunky, subifds=1, rowsperstrip=5, metadata=None, software=False)
            writer.write(chunky[::2, ::2], subfiletype=1, metadata=None, software=False,
                         extratags=[(42113, "s", 0, "987", False)])
        with tifffile.TiffFile(path) as file:
            assert len(file.pages) == 1
            base = file.pages[0]
            assert len(base.pages) == 1 and base.pages[0].tags[42113].value == "987"
            np.testing.assert_array_equal(base.asarray(), chunky, strict=True)
            np.testing.assert_array_equal(base.pages[0].asarray(), chunky[::2, ::2], strict=True)
    (directory / "tiff-base.le").write_bytes(chunky.astype("<u2").tobytes())

    manifest = Path(__file__).with_name("corpus.sha256")
    actual = [f"{sha256(path.read_bytes()).hexdigest()}  {path.name}" for path in sorted(directory.iterdir())]
    assert actual == manifest.read_text().splitlines(), "independent fixture digests differ"
    print("Pillow validated Adam7, progressive JPEG and Adobe CMYK; tifffile verified the Classic/BigTIFF witnesses")


def png_coding(data):
    offset = len(PNG_MAGIC)
    compressed = bytearray()
    while offset < len(data):
        size = struct.unpack_from(">I", data, offset)[0]
        if data[offset + 4:offset + 8] == b"IDAT":
            compressed += data[offset + 8:offset + 8 + size]
        offset += size + 12
    filtered = zlib.decompress(compressed)
    stride = WIDTH * 4 + 1
    assert len(filtered) == HEIGHT * stride
    first_block_type = (compressed[2] >> 1) & 3
    return sorted(set(filtered[0::stride])), first_block_type


def benchmark(operation, repeats=12, rounds=3):
    result = operation()
    elapsed = []
    for _ in range(rounds):
        start = time.perf_counter_ns()
        for _ in range(repeats):
            result = operation()
        elapsed.append(time.perf_counter_ns() - start)
    assert result
    return {"iterations": repeats, "elapsed_ns": elapsed, "median_ns_per_image": statistics.median(elapsed) / repeats}


def verify(directory, path):
    raw_png = (directory / "png.rgba").read_bytes()
    raw_jpeg = (directory / "jpeg.gray").read_bytes()
    png, png_meta, mode = reopen(path.read_bytes())
    assert mode == "RGBA" and png.tobytes() == raw_png and png_meta[KEYWORD] == TEXT
    assert path.read_bytes()[28] == 0
    jpeg_path = path.with_suffix(".jpg")
    jpeg_data = jpeg_path.read_bytes()
    jpeg, jpeg_meta, mode = reopen(jpeg_data)
    assert mode == "L" and jpeg.shape == (HEIGHT, WIDTH)
    assert jpeg_meta["exif"] == (directory / "orientation.exif").read_bytes()
    assert 0xC0 in dict(jpeg_codes(jpeg_data))
    reference = np.frombuffer(raw_jpeg, dtype=np.uint8).reshape((HEIGHT, WIDTH))
    error = np.abs(jpeg.astype(np.int16) - reference)
    print(f"D baseline JPEG reopen: maximum {error.max()}, mean {error.mean():.4f}")
    assert error.max() <= 16 and error.mean() <= 2.5
    native_reopen = np.frombuffer(path.with_suffix(".roundtrip-plane").read_bytes(), dtype=np.uint8)
    assert np.abs(native_reopen.reshape(reference.shape).astype(np.int16) - jpeg).max() <= 3

    same_jpeg = (directory / "baseline.jpg").read_bytes()
    same_png = (directory / "ordinary.png").read_bytes()
    jpeg_plane = np.frombuffer(path.with_suffix(".plane").read_bytes(), dtype=np.uint8).reshape(reference.shape)
    native_error = np.abs(jpeg_plane.astype(np.int16) - reopen(same_jpeg)[0])
    assert native_error.max() <= 3
    print(f"Identical JPEG input, gray D plane vs Pillow: maximum {native_error.max()}, mean {native_error.mean():.4f}")

    tile = path.with_suffix(".tile.tif").read_bytes()
    with tifffile.TiffFile(BytesIO(tile)) as file:
        page = file.pages[0]
        assert file.is_bigtiff and page.is_tiled and page.compression == 7
        assert page.shape == (128, 128) and (page.tilelength, page.tilewidth) == page.shape
        offset, = page.dataoffsets
        length, = page.databytecounts
    oracle_tile, _, mode = reopen(tile[offset:offset + length])
    assert mode == "L" and oracle_tile.shape == (128, 128)
    native_tile = np.frombuffer(path.with_suffix(".tile-plane").read_bytes(), dtype=np.uint8).reshape((128, 128))
    tile_delta = np.abs(native_tile.astype(np.int16) - oracle_tile)
    assert tile_delta.max() <= 3
    tile_loss = np.abs(oracle_tile.astype(np.int16) - reference[:128, :128])
    assert tile_loss.max() <= 25 and tile_loss.mean() <= 3
    print(f"BigTIFF 128x128 JPEG tile: decoded-plane delta {tile_delta.max()}, "
          f"loss maximum {tile_loss.max()}, mean {tile_loss.mean():.4f}")

    image_png = Image.frombytes("RGBA", (WIDTH, HEIGHT), raw_png)
    image_jpeg = Image.frombytes("L", (WIDTH, HEIGHT), raw_jpeg)
    text = PngInfo()
    text.add_text(KEYWORD, TEXT)
    exif = (directory / "orientation.exif").read_bytes()

    def png_write():
        return encode(image_png, "PNG", compress_level=6, pnginfo=text)

    def jpeg_write():
        return encode(image_jpeg, "JPEG", quality=90, exif=exif)

    def reference_read(encoded):
        with Image.open(BytesIO(encoded)) as image:
            return image.tobytes()

    reference_png = png_write()
    native_filters, native_block_type = png_coding(path.read_bytes())
    reference_filters, reference_block_type = png_coding(reference_png)
    print(f"PNG output D {path.stat().st_size} bytes, filters {native_filters}, first Deflate BTYPE {native_block_type}; "
          f"Pillow {len(reference_png)} bytes, filters {reference_filters}, first Deflate BTYPE {reference_block_type}")
    print(f"JPEG output D {jpeg_path.stat().st_size} bytes; Pillow {len(jpeg_write())} bytes")
    for name, operation in (
        ("png-read", lambda: reference_read(same_png)), ("png-write", png_write),
        ("jpeg-read", lambda: reference_read(same_jpeg)), ("jpeg-write", jpeg_write),
    ):
        print("Pillow", name, benchmark(operation, repeats=3 if name == "png-write" else 12))


if __name__ == "__main__":
    print(f"Pillow {pillow_version}, JPEG {features.version_codec('jpg')}, "
          f"libjpeg-turbo {features.version_feature('libjpeg_turbo')}, "
          f"zlib {features.version_codec('zlib')}, tifffile {tifffile.__version__}, NumPy {np.__version__}")
    operation, directory = sys.argv[1:3]
    if operation == "generate":
        generate(Path(directory))
    elif operation == "verify":
        verify(Path(directory), Path(sys.argv[3]))
    else:
        sys.exit(2)
