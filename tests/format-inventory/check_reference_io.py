#!/usr/bin/env python3
"""Exercise external readers and writers for the format inventory.

All inputs come from synthetic arrays. These checks measure reference
interoperability and representation, independently of imageio-d.
"""

import argparse
from hashlib import sha256
from importlib.metadata import version
import json
from pathlib import Path
import struct
import subprocess

from astropy.io import fits
import imagecodecs as codecs
import numpy as np
import OpenEXR
from PIL import Image, features
from pydicom import dcmread
from pydicom.dataset import FileDataset, FileMetaDataset
from pydicom.uid import ExplicitVRLittleEndian, SecondaryCaptureImageStorage


def check_exr(directory):
    y, x = np.indices((7, 11))
    channels = {
        "density": ((x - y * 4) / 8).astype(np.float16),
        "signal": ((2**18 + x - y * 23) / 32).astype(np.float32),
        "id": (2**31 + x + y * 2048).astype(np.uint32),
    }
    header = {
        "type": OpenEXR.scanlineimage,
        "compression": OpenEXR.ZIP_COMPRESSION,
        "dataWindow": ((-3, 4), (7, 10)),
        "displayWindow": ((-5, 0), (12, 13)),
        "pixelAspectRatio": 1.25,
        "comments": "synthetic native-channel inventory fixture",
    }
    path = directory / "native.exr"
    OpenEXR.File(header.copy(), channels.copy()).write(str(path))
    with OpenEXR.File(str(path), separate_channels=True) as reopened:
        assert len(reopened.parts) == 1
        actual_header = reopened.header()
        actual_channels = reopened.channels()
        assert actual_channels.keys() == channels.keys()
        for name, pixels in channels.items():
            channel = actual_channels[name]
            assert channel.xSampling == channel.ySampling == 1
            np.testing.assert_array_equal(channel.pixels, pixels, strict=True)
        for key in ("type", "compression", "pixelAspectRatio", "comments"):
            assert actual_header[key] == header[key]
        for key in ("dataWindow", "displayWindow"):
            np.testing.assert_array_equal(actual_header[key], header[key])
    return {"samples": "exact HALF, FLOAT, UINT", "layout": "ZIP scanlines with distinct data/display windows"}


def check_rgbe(directory):
    y, x = np.indices((6, 19))
    mantissas = np.stack((128.375 + x, 12 + y * 11, 99 - x * 2), axis=-1).astype(np.float32)
    pixels = np.ldexp(mantissas, (y[..., None] * 4 + x[..., None] % 3) - 13)
    pixels[0, 0] = 0
    payload = codecs.rgbe_encode(pixels, header=True, rle=True)
    (directory / "quantized.hdr").write_bytes(payload)
    head, body = payload.split(b"\n\n", 1)
    assert b"FORMAT=32-bit_rle_rgbe" in head.splitlines()
    orientation, scanlines = body.split(b"\n", 1)
    assert orientation == b"-Y 6 +X 19" and scanlines[0:4] == b"\x02\x02\x00\x13"

    reopened = codecs.rgbe_decode(payload, header=True, rle=True)
    assert reopened.shape == pixels.shape and reopened.dtype == np.float32
    assert (reopened[0, 0] == 0).all()
    _, exponent = np.frexp(pixels.max(axis=-1, keepdims=True))
    step = np.ldexp(np.ones_like(exponent, dtype=np.float32), exponent - 8)
    error_in_steps = np.abs(reopened - pixels) / step
    assert error_in_steps.max() <= 1
    return {"samples": "within one shared-exponent quantization step",
            "maximum_error_in_steps": float(error_in_steps.max()), "layout": "-Y +X RGBE scanline RLE"}


def check_jpeg2000(directory):
    y, x = np.indices((37, 51))
    pixels = ((x * 1117 + y * 4591 + 48000) & 0xFFFF).astype(np.uint16)
    payload = codecs.jpeg2k_encode(pixels, codecformat="JP2", bitspersample=16,
                                    reversible=True, mct=False, numthreads=1)
    (directory / "gray16.jp2").write_bytes(payload)
    assert payload[:12] == bytes.fromhex("0000000c6a5020200d0a870a")
    np.testing.assert_array_equal(codecs.jpeg2k_decode(payload, numthreads=1), pixels, strict=True)
    with Image.open(directory / "gray16.jp2", formats=["JPEG2000"]) as reopened:
        assert reopened.size == (51, 37)
        np.testing.assert_array_equal(np.asarray(reopened), pixels, strict=True)
    return {"samples": "exact UInt16", "layout": "reversible JP2",
            "Pillow_backend": features.version_codec("jpg_2000")}


def check_jpegxr(directory):
    y, x = np.indices((33, 35))
    pixels = ((x * 8357 + y * 1213 + 2000) & 0xFFFF).astype(np.uint16)
    payload = codecs.jpegxr_encode(pixels, level=0)
    (directory / "gray16.jxr").write_bytes(payload)
    assert payload[:4] == b"II\xbc\x01"
    np.testing.assert_array_equal(codecs.jpegxr_decode(payload), pixels, strict=True)
    return {"samples": "exact UInt16", "layout": "lossless gray JPEG XR"}


def check_fits(directory):
    y, x = np.indices((11, 13))
    stored = (y * 1213 - x * 1237 - 17).astype(np.int16)
    stored[0, 0] = -32768
    path = directory / "stored.fits"
    unit = fits.PrimaryHDU(stored)
    unit.header["BSCALE"] = 0.25
    unit.header["BZERO"] = 100.0
    unit.header["BLANK"] = -32768
    unit.header["BUNIT"] = "count"
    unit.writeto(path)
    with fits.open(path, do_not_scale_image_data=True) as reopened:
        assert len(reopened) == 1
        header = reopened[0].header
        assert (header["BITPIX"], header["NAXIS1"], header["NAXIS2"]) == (16, 13, 11)
        assert (header["BSCALE"], header["BZERO"], header["BLANK"], header["BUNIT"]) == (0.25, 100, -32768, "count")
        assert reopened[0].data.dtype == np.dtype(">i2")
        np.testing.assert_array_equal(reopened[0].data, stored)
    payload = path.read_bytes()
    assert len(payload) == 2 * 2880
    assert payload[2880:2880 + stored.nbytes] == stored.astype(">i2").tobytes()

    floats = ((y - x * 13) / 8).astype(np.float32)
    float_path = directory / "float.fits"
    fits.PrimaryHDU(floats).writeto(float_path)
    with fits.open(float_path, do_not_scale_image_data=True) as reopened:
        assert reopened[0].header["BITPIX"] == -32
        assert reopened[0].data.dtype == np.dtype(">f4")
        np.testing.assert_array_equal(reopened[0].data, floats)
    return {"samples": "exact signed Int16 and Float32", "layout": "uncompressed 2-D primary HDU",
            "metadata": "stored array compared without BSCALE/BZERO or BLANK conversion"}


def check_dicom(directory):
    y, x = np.indices((13, 15))
    samples = ((x * 17 + y * 53) & 255).astype(np.uint8)
    path = directory / "synthetic.dcm"
    instance = "2.25.227145652433130589147936245923466239292"
    file_meta = FileMetaDataset()
    file_meta.TransferSyntaxUID = ExplicitVRLittleEndian
    file_meta.MediaStorageSOPClassUID = SecondaryCaptureImageStorage
    file_meta.MediaStorageSOPInstanceUID = instance
    file = FileDataset(str(path), {}, file_meta=file_meta, preamble=bytes(128))
    file.SOPClassUID = SecondaryCaptureImageStorage
    file.SOPInstanceUID = instance
    file.Modality = "OT"
    file.ConversionType = "WSD"
    file.set_pixel_data(samples, "MONOCHROME2", bits_stored=8, generate_instance_uid=False)
    file.save_as(path, enforce_file_format=True)

    assert path.read_bytes()[128:132] == b"DICM"
    reopened = dcmread(path)
    assert reopened.file_meta.TransferSyntaxUID == ExplicitVRLittleEndian
    assert reopened.SOPInstanceUID == instance and reopened.PhotometricInterpretation == "MONOCHROME2"
    assert (reopened.Rows, reopened.Columns, reopened.BitsAllocated, reopened.BitsStored,
            reopened.HighBit, reopened.PixelRepresentation) == (13, 15, 8, 8, 7, 0)
    np.testing.assert_array_equal(reopened.pixel_array, samples, strict=True)
    assert reopened.PixelData == samples.tobytes() + b"\0"  # Odd byte count followed by even-length padding.
    return {"samples": "exact UInt8", "layout": "Explicit VR Little Endian, one synthetic monochrome frame"}


def check_dds(directory):
    y, x = np.indices((11, 17))
    pixels = np.stack((x * 13, y * 19, (x + y) * 9, (x * 11 + y * 17) & 255), axis=-1).astype(np.uint8)
    path = directory / "rgba8.dds"
    Image.fromarray(pixels).save(path, format="DDS")
    assert path.read_bytes()[:4] == b"DDS "
    with Image.open(path, formats=["DDS"]) as reopened:
        assert reopened.size == (17, 11) and reopened.mode == "RGBA"
        np.testing.assert_array_equal(np.asarray(reopened), pixels, strict=True)

    # A separate BC1 fixture compares two decoder implementations on a non-block-aligned extent.
    blocks = np.full((7, 9, 3), (255, 0, 0), dtype=np.uint8)
    compressed = directory / "bc1.dds"
    Image.fromarray(blocks).save(compressed, format="DDS", pixel_format="DXT1")
    assert compressed.read_bytes()[84:88] == b"DXT1"
    with Image.open(compressed, formats=["DDS"]) as decoded:
        np.testing.assert_array_equal(np.asarray(decoded.convert("RGB")), blocks, strict=True)
    independent = codecs.dds_decode(compressed.read_bytes())
    np.testing.assert_array_equal(independent[..., :3], blocks, strict=True)
    return {"samples": "exact RGBA8 and BC1 solid-red witness", "layout": "one 2-D surface; no mip selection"}


def ktx_call(executable, *args):
    return subprocess.check_output([executable, *args], text=True, timeout=30).strip()


def check_ktx2(directory, executable):
    y, x = np.indices((9, 13))
    pixels = np.stack((x * 19, y * 23, (x + y) * 11, (x ^ y) * 13), axis=-1).astype(np.uint8)
    original = directory / "ktx-input.rgba"
    original.write_bytes(pixels.tobytes())
    path = directory / "rgba8.ktx2"
    ktx_call(executable, "create", "--raw", "--format", "R8G8B8A8_UNORM",
             "--width", "13", "--height", "9", original, path)
    ktx_call(executable, "validate", "--warnings-as-errors", path)
    extracted = directory / "ktx-extracted.rgba"
    ktx_call(executable, "extract", "--raw", "--level", "0", path, extracted)
    assert extracted.read_bytes() == original.read_bytes()
    raw = path.read_bytes()
    assert raw[:12] == bytes.fromhex("ab4b5458203230bb0d0a1a0a")
    assert struct.unpack_from("<9I", raw, 12) == (37, 1, 13, 9, 0, 0, 1, 1, 0)
    offset, length, uncompressed = struct.unpack_from("<3Q", raw, 80)
    assert length == uncompressed == pixels.nbytes
    assert raw[offset:offset + length] == original.read_bytes()
    return {"samples": "exact RGBA8", "layout": "R8G8B8A8_UNORM, one level, no supercompression"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ktx", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    ktx_version = ktx_call(args.ktx, "--version")
    assert ktx_version == "ktx version: v4.4.2"
    versions = {name: version(name) for name in ("astropy", "imagecodecs", "numpy", "OpenEXR", "Pillow", "pydicom")}
    versions |= {"ktx": ktx_version, "jpeg2k": codecs.jpeg2k_version(),
                 "jpegxr": codecs.jpegxr_version(), "dds": codecs.dds_version()}
    print(json.dumps(versions, sort_keys=True))
    results = {}
    for name, check in (
        ("OpenEXR", check_exr), ("Radiance HDR", check_rgbe), ("JPEG 2000", check_jpeg2000),
        ("JPEG XR", check_jpegxr), ("FITS", check_fits), ("DICOM", check_dicom), ("DDS", check_dds),
    ):
        results[name] = check(args.output)
        print(f"{name}: {results[name]}")
    results["KTX2"] = check_ktx2(args.output, args.ktx)
    print(f"KTX2: {results['KTX2']}")
    files = {path.name: {"bytes": path.stat().st_size, "sha256": sha256(path.read_bytes()).hexdigest()}
             for path in sorted(args.output.iterdir())}
    receipt = {"result": "PASS", "oracles": versions, "formats": results, "files": files}
    (args.output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
