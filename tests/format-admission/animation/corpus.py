#!/usr/bin/env python3
"""Independent APNG and GIF structure fixtures and APNG writer oracle."""

from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import sys
import zlib

SIG = b"\x89PNG\r\n\x1a\n"
WIDTH, HEIGHT = 5, 4
LARGE_WIDTH, LARGE_HEIGHT = 513, 257
PALETTE = ((210, 43, 61, 255), (27, 194, 59, 255), (219, 80, 234, 0), (33, 75, 235, 255))
CONTROLS = (
    (5, 4, 0, 0, 1, 10, 0, 0),
    (3, 2, 1, 1, 2, 0, 1, 1),
    (2, 3, 0, 0, 15, 1000, 2, 0),
    (1, 1, 4, 3, 7, 100, 0, 1),
)


def chunk(tag, data=b""):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))


def raw_frame(index, control, indexed):
    width, height, *_ = control
    pixels = [(x + 2 * y + index) % len(PALETTE) for y in range(height) for x in range(width)]
    if indexed:
        return bytes(pixels)
    return bytes(c for pixel in pixels for c in PALETTE[pixel])


def filtered(frame, width, height, components, filters=True):
    stride = width * components
    rows = bytearray()
    for y in range(height):
        row = frame[y * stride:(y + 1) * stride]
        code = y % 3 if filters else 0
        rows.append(code)
        for x, value in enumerate(row):
            delta = (row[x - components] if x >= components else 0) if code == 1 else (
                frame[(y - 1) * stride + x] if code == 2 else 0)
            rows.append((value - delta) & 255)
    return zlib.compress(rows)


def apng(width, height, controls, frames, indexed=False, poster=None, plays=3):
    prefix = SIG + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 3 if indexed else 6,
                                            0, 0, 0))
    result = prefix + chunk(b"acTL", struct.pack(">II", len(controls), plays))
    if indexed:
        result += chunk(b"PLTE", bytes(c for rgb in PALETTE for c in rgb[:3]))
        result += chunk(b"tRNS", bytes(a for _, _, _, a in PALETTE[:3]))
    components = 1 if indexed else 4

    def append_data(data, use_idat, sequence):
        encoded = bytearray()
        for part in (data[:5], data[5:]):
            if use_idat:
                encoded.extend(chunk(b"IDAT", part))
            else:
                encoded.extend(chunk(b"fdAT", struct.pack(">I", sequence) + part))
                sequence += 1
        return encoded, sequence

    if poster is not None:
        result += append_data(filtered(poster, width, height, components), True, 0)[0]
    sequence = 0
    for i, (control, frame) in enumerate(zip(controls, frames, strict=True)):
        result += chunk(b"fcTL", struct.pack(">IIIIIHHBB", sequence, *control))
        sequence += 1
        data = filtered(frame, control[0], control[1], components)
        encoded, sequence = append_data(data, i == 0 and poster is None, sequence)
        result += encoded
    return result + chunk(b"IEND")


def gif_fixture():
    # The fixture writer uses a clear for each literal. No shared decoder is involved.
    def image(width, height, x, y, indices, palette=None, interlaced=False):
        flags = (0x81 if palette else 0) | (0x40 if interlaced else 0)
        descriptor = b"," + struct.pack("<HHHHB", x, y, width, height, flags)
        if palette:
            descriptor += bytes(c for rgb in palette for c in rgb[:3])
        codes = [item for index in indices for item in (4, index)] + [5]
        word = sum(code << (3 * i) for i, code in enumerate(codes))
        payload = word.to_bytes((len(codes) * 3 + 7) // 8, "little")
        return descriptor + bytes([2, len(payload)]) + payload + b"\0"

    header = b"GIF89a" + struct.pack("<HHBBB", 5, 4, 0x81, 0, 0)
    header += bytes(c for rgb in PALETTE for c in rgb[:3])
    loop = b"!\xff\x0bNETSCAPE2.0\x03\x01\x02\x00\x00"
    gce0 = b"!\xf9\x04\x04\x0a\x00\x00\x00"
    gce1 = b"!\xf9\x04\x09\x03\x00\x02\x00"
    return (header + loop + gce0 + image(5, 4, 0, 0, [0] * 20)
            + gce1 + image(3, 2, 1, 1, [1, 2, 1, 2, 1, 2], (*PALETTE[1:], PALETTE[0]), interlaced=True) + b";")


def iter_chunks(data):
    assert data.startswith(SIG)
    offset = len(SIG)
    while offset < len(data):
        length, tag = struct.unpack_from(">I4s", data, offset)
        payload = data[offset + 8:offset + 8 + length]
        checksum = struct.unpack_from(">I", data, offset + 8 + length)[0]
        assert checksum == zlib.crc32(tag + payload)
        yield tag, payload
        offset += length + 12
    assert offset == len(data)


def edit_chunk(data, tag, transform, occurrence=0):
    edited = bytearray(SIG)
    for name, payload in iter_chunks(data):
        if name == tag:
            if occurrence == 0:
                payload = transform(payload)
            occurrence -= 1
        edited.extend(chunk(name, payload))
    return bytes(edited)


def fixtures():
    inputs = {}
    for indexed, name in ((False, "rgba"), (True, "indexed")):
        frames = [raw_frame(i, control, indexed) for i, control in enumerate(CONTROLS)]
        inputs[f"{name}.png"] = apng(WIDTH, HEIGHT, CONTROLS, frames, indexed)
        for i, frame in enumerate(frames):
            inputs[f"{name}-{i}.raw"] = frame
    poster = bytes(PALETTE[1]) * (WIDTH * HEIGHT)
    rect_frames = [raw_frame(i + 1, control, False) for i, control in enumerate(CONTROLS[1:])]
    inputs["poster.png"] = apng(WIDTH, HEIGHT, CONTROLS[1:], rect_frames, poster=poster, plays=0)
    inputs["poster.raw"] = poster
    inputs["headers.gif"] = gif_fixture()
    inputs["short.gif"] = inputs["headers.gif"][:-1]

    good = inputs["rgba.png"]
    inputs.update({
        "short-frame.png": good[:-10],
        "count-high.png": edit_chunk(good, b"acTL", lambda d: struct.pack(">I", 5) + d[4:]),
        "count-low.png": edit_chunk(good, b"acTL", lambda d: struct.pack(">I", 3) + d[4:]),
        "count-zero.png": edit_chunk(good, b"acTL", lambda d: bytes(4) + d[4:]),
        "count-huge.png": edit_chunk(good, b"acTL", lambda d: b"\xff" * 4 + d[4:]),
        "bad-sequence.png": edit_chunk(good, b"fdAT", lambda d: bytes(4) + d[4:]),
        "bad-rectangle.png": edit_chunk(good, b"fcTL",
                                        lambda d: d[:12] + b"\xff" * 4 + d[16:], 1),
        "bad-default.png": edit_chunk(good, b"fcTL", lambda d: d[:4] + struct.pack(">I", 4) + d[8:]),
        "bad-disposal.png": edit_chunk(good, b"fcTL", lambda d: d[:24] + b"\xff" + d[25:], 1),
        "bad-crc.png": good[:-1] + bytes([good[-1] ^ 1]),
    })
    invalid_samples = [raw_frame(i, control, True) for i, control in enumerate(CONTROLS)]
    invalid_samples[1] = b"\xff" + invalid_samples[1][1:]
    inputs["bad-index.png"] = apng(WIDTH, HEIGHT, CONTROLS, invalid_samples, True)
    inputs["bad-deflate.png"] = edit_chunk(good, b"fdAT", lambda d: d[:4] + b"\x00" + d[5:])
    large_controls = (
        (LARGE_WIDTH, LARGE_HEIGHT, 0, 0, 1, 10, 0, 0),
        (129, 71, 23, 41, 1, 30, 2, 1),
    )
    large_frames = [raw_frame(i, control, False) for i, control in enumerate(large_controls)]
    inputs["large.png"] = apng(LARGE_WIDTH, LARGE_HEIGHT, large_controls, large_frames)
    for i, frame in enumerate(large_frames):
        inputs[f"large-{i}.raw"] = frame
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


def check_written(path, corpus, indexed):
    frames, controls, sequence_numbers = [], [], []
    palette = []
    size, loops, kind = None, None, None
    for tag, payload in iter_chunks(path.read_bytes()):
        if tag == b"IHDR":
            size = struct.unpack_from(">II", payload)
            assert payload[8:] == bytes([8, 3 if indexed else 6, 0, 0, 0])
        elif tag == b"acTL":
            loops = struct.unpack(">II", payload)
        elif tag == b"PLTE":
            palette = [list(payload[i:i + 3]) + [255] for i in range(0, len(payload), 3)]
        elif tag == b"tRNS":
            for i, alpha in enumerate(payload):
                palette[i][3] = alpha
        elif tag == b"fcTL":
            sequence, *control = struct.unpack(">IIIIIHHBB", payload)
            sequence_numbers.append(sequence)
            controls.append(tuple(control))
            frames.append(bytearray())
        elif tag == b"IDAT":
            assert len(frames) == 1
            frames[-1].extend(payload)
        elif tag == b"fdAT":
            assert len(frames) > 1
            sequence_numbers.append(struct.unpack_from(">I", payload)[0])
            frames[-1].extend(payload[4:])
        kind = tag
    assert size == (WIDTH, HEIGHT) and kind == b"IEND" and loops == (4, 3)
    assert controls == list(CONTROLS)
    assert sequence_numbers == list(range(len(sequence_numbers)))
    if indexed:
        assert palette == list(map(list, PALETTE))
    for i, (packet, control) in enumerate(zip(frames, controls, strict=True)):
        raw = zlib.decompress(packet)
        stride = control[0] * (1 if indexed else 4) + 1
        assert len(raw) == stride * control[1] and not any(raw[::stride])
        decoded = b"".join(raw[start + 1:start + stride] for start in range(0, len(raw), stride))
        assert decoded == (corpus / f"{'indexed' if indexed else 'rgba'}-{i}.raw").read_bytes()


def verify_external_frames(path, corpus, indexed):
    from PIL import Image

    # FFmpeg provides presentation pixels. Pillow is a separate timing/control oracle.
    presented = subprocess.check_output(["ffmpeg", "-v", "error", "-i", path, "-fps_mode",
                                         "passthrough", "-pix_fmt", "rgba", "-f", "rawvideo", "-"])
    frame_size = WIDTH * HEIGHT * 4
    assert len(presented) == frame_size * len(CONTROLS)
    with Image.open(path) as image:
        assert image.n_frames == len(CONTROLS) and image.info["loop"] == 3
        canvas = Image.new("RGBA", (WIDTH, HEIGHT))
        for i, (width, height, x, y, num, den, disposal, blend) in enumerate(CONTROLS):
            before = canvas.copy()
            raw = (corpus / f"{'indexed' if indexed else 'rgba'}-{i}.raw").read_bytes()
            if indexed:
                raw = bytes(c for sample in raw for c in PALETTE[sample])
            patch = Image.frombytes("RGBA", (width, height), raw)
            if blend:
                canvas.alpha_composite(patch, (x, y))
            else:
                canvas.paste(patch, (x, y))
            image.seek(i)
            assert abs(image.info["duration"] - num * 1000 / (den or 100)) < 0.001
            assert image.dispose_extent == (x, y, x + width, y + height)
            assert image.info["disposal"] == disposal and image.info["blend"] == blend
            actual = presented[i * frame_size:(i + 1) * frame_size]
            assert actual == canvas.tobytes(), (path, i)
            if disposal == 1:
                canvas.paste((0, 0, 0, 0), (x, y, x + width, y + height))
            elif disposal == 2:
                canvas = before


def verify(corpus, output, external=False):
    for indexed, path in ((False, output), (True, output.parent / "indexed-output.png")):
        check_written(path, corpus, indexed)
        print(f"{path.name}: sequence, controls, palette and raw frames match")
        if external:
            verify_external_frames(path, corpus, indexed)
    if external:
        import PIL
        from PIL import Image

        with Image.open(corpus / "headers.gif") as image:
            assert image.n_frames == 2 and image.info["loop"] == 2
            image.seek(1)
            assert image.info["duration"] == 30 and image.disposal_method == 2
            assert image.dispose_extent == (1, 1, 4, 3)
        ffmpeg = subprocess.check_output(["ffmpeg", "-version"], text=True).splitlines()[0]
        print(f"{ffmpeg}: composited RGBA and indexed APNG frames verified")
        print(f"Pillow {PIL.__version__}: APNG controls and GIF metadata verified")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    if command == "generate" and len(args) == 1:
        generate(Path(args[0]))
    elif command in ("verify", "verify-external") and len(args) == 2:
        verify(*map(Path, args), external=command == "verify-external")
    else:
        sys.exit("use generate DIRECTORY or verify/verify-external CORPUS ENCODED")
