#!/usr/bin/env python3
"""Independent outputs from libheif, libavif and libjxl for the container experiment."""

from hashlib import sha256
from io import BytesIO
from pathlib import Path
import struct
import sys

import imagecodecs as codecs
import numpy as np
from PIL import Image
import pillow_heif as heif

SIDE = 64
JXL_SIGNATURE = bytes.fromhex("0000000c4a584c200d0a870a")


def box(kind, data):
    return struct.pack(">I4s", 8 + len(data), kind) + data


def write_box_report(directory, name, data):
    """The oracle fixtures have one mdat containing exactly the one coded item."""
    position = 0
    payloads = []
    while position < len(data):
        size, kind = struct.unpack_from(">I4s", data, position)
        assert 8 <= size <= len(data) - position
        if kind == b"mdat":
            payloads.append(data[position + 8:position + size])
        position += size
    assert len(payloads) == 1 and payloads[0]
    (directory / (name + ".item")).write_bytes(payloads[0])
    (directory / (name + ".source")).write_bytes(data)



def make_heif_variant(*, item_type=b"hvc1", data_ref=0, base=None, extent_offset=0):
    """Use 32-bit item IDs, 64-bit fields and a large-size mdat with sentinel bytes."""
    ftyp = box(b"ftyp", b"mif1\0\0\0\0mif1")
    mdat = struct.pack(">I4sQ", 1, b"mdat", 22) + b"opaque"
    item_id = 65537
    if base is None:
        base = len(ftyp) + 16
    handler = box(b"hdlr", b"\0" * 8 + b"pict" + b"\0" * 13)
    primary = box(b"pitm", struct.pack(">II", 0x01000000, item_id))
    location = box(b"iloc", struct.pack(">IHIIHHQHQQ", 0x02000000, 0x8880, 1,
                                       item_id, 0, data_ref, base, 1, extent_offset, 6))
    entry = box(b"infe", struct.pack(">IIH4s", 0x03000000, item_id, 0, item_type) + b"\0")
    info = box(b"iinf", struct.pack(">II", 0x01000000, 1) + entry)
    return ftyp + mdat + box(b"meta", b"\0" * 4 + handler + primary + location + info)


def generate(directory):
    directory.mkdir()
    yy, xx = np.indices((SIDE, SIDE))
    rgb = np.stack((50 + 2 * xx, 60 + 2 * yy, 80 + xx + yy), axis=-1).astype(np.uint8)
    heif.register_heif_opener(thumbnails=False, depth_images=False)
    encoded = BytesIO()
    Image.fromarray(rgb).save(encoded, format="HEIF", quality=90,
                              enc_params={"x265:pools": "none", "x265:frame-threads": "1"})
    heic = encoded.getvalue()
    with Image.open(BytesIO(heic)) as image:
        decoded = np.asarray(image.convert("RGB"), dtype=np.int16)
    error = np.abs(decoded - rgb)
    assert error.shape == rgb.shape and error.max() <= 6 and error.mean() <= 2
    print(f"HEIC external write/reopen: maximum absolute RGB error {error.max()}, mean {error.mean():.3f}")
    write_box_report(directory, "heic", heic)

    for bit_depth in (10, 12):
        grayscale = ((13 * xx + 29 * yy) & ((1 << bit_depth) - 1)).astype(np.uint16)
        avif = codecs.avif_encode(grayscale, level=100, bitspersample=bit_depth, pixelformat="YUV400",
                                  primaries="BT2020", transfer="SMPTE2084", speed=8, numthreads=1)
        reopened = codecs.avif_decode(avif, numthreads=1)
        assert reopened.dtype == np.uint16 and np.array_equal(reopened, grayscale)
        print(f"AVIF external write/reopen: {bit_depth}-bit gray exact with BT.2020/PQ signaling")
        assert b"nclx\x00\x09\x00\x10" in avif
        write_box_report(directory, f"avif{bit_depth}", avif)

    rgba = np.concatenate((rgb, ((xx ^ yy) * 4).astype(np.uint8)[..., None]), axis=-1)
    for bits, pixels in ((8, rgba), (12, (rgba.astype(np.uint32) * 4095 // 255).astype(np.uint16))):
        raw = codecs.jpegxl_encode(pixels, bitspersample=bits, lossless=True, usecontainer=False, numthreads=1)
        assert raw[:2] == b"\xff\x0a"
        assert np.array_equal(codecs.jpegxl_decode(raw, numthreads=1), pixels)
        (directory / f"jxl{bits}.raw").write_bytes(raw)
        np.save(directory / f"jxl{bits}.npy", pixels, allow_pickle=False)

    # Split the signature across extents and put opaque metadata between the parts.
    raw = (directory / "jxl8.raw").read_bytes()
    split = (JXL_SIGNATURE + box(b"ftyp", b"jxl \0\0\0\0jxl ")
             + box(b"jxlp", struct.pack(">I", 0) + raw[:1])
             + box(b"xml ", b"<technical-fixture/>")
             + box(b"jxlp", struct.pack(">I", 0x80000001) + raw[1:]))
    assert np.array_equal(codecs.jpegxl_decode(split, numthreads=1), rgba)
    (directory / "split.jxl").write_bytes(split)

    wide = make_heif_variant()
    for name, fixture in (
        ("wide", wide),
        ("external", make_heif_variant(data_ref=1)),
        ("derived", make_heif_variant(item_type=b"grid")),
        ("sequence", wide[:8] + b"msf1" + wide[12:]),
        ("outside", make_heif_variant(base=4)),
        ("overflow", make_heif_variant(base=0xffffffffffffffff, extent_offset=20)),
    ):
        (directory / (name + ".heif")).write_bytes(fixture)

    manifest_path = Path(__file__).with_name("corpus.sha256")
    actual = [f"{sha256(path.read_bytes()).hexdigest()}  {path.name}"
              for path in sorted(directory.iterdir())]
    assert actual == manifest_path.read_text().splitlines(), "encoded inputs differ from the committed corpus"


def verify(directory, encoded):
    for bits, path in ((8, encoded), (12, encoded.with_suffix(".jxl12"))):
        output = path.read_bytes()
        raw = (directory / f"jxl{bits}.raw").read_bytes()
        assert output[:12] == JXL_SIGNATURE
        assert output[32:40] == struct.pack(">I4s", len(raw) + 8, b"jxlc")
        assert output[40:] == raw
        pixels = np.load(directory / f"jxl{bits}.npy", allow_pickle=False)
        assert np.array_equal(codecs.jpegxl_decode(output, numthreads=1), pixels)
        print(f"libjxl independently reopened D wrapper with exact {bits}-bit RGBA, {len(raw)} payload bytes")

    for name in ("avif10", "avif12", "heic"):
        assert encoded.with_suffix("." + name).read_bytes() == (directory / (name + ".item")).read_bytes()
        print(f"{name}: D primary item range matched the sole independent mdat payload exactly")


if __name__ == "__main__":
    info = heif.libheif_info()
    assert info["libheif"] == "1.21.2"
    assert codecs.avif_version() == "libavif 1.4.2" and codecs.jpegxl_version() == "libjxl 0.13.0"
    print(f"libheif {info['libheif']} ({info['HEIF']}); {codecs.avif_version()}; {codecs.jpegxl_version()}")
    if sys.argv[1] == "generate":
        generate(Path(sys.argv[2]))
    elif sys.argv[1] == "verify":
        verify(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        sys.exit(2)
