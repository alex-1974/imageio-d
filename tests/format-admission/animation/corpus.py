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


GIF_CONTROLS = (
    (5, 4, 0, 0, 10, 1, None),
    (3, 2, 1, 1, 3, 2, 2),
    (2, 3, 0, 0, 15, 3, None),
)
GIF_LOCAL = (*PALETTE[1:], PALETTE[0])
GIF_FRAMES = (bytes(20), bytes([1, 2, 1, 2, 1, 2]), bytes([3, 1, 0, 1, 2, 3]))


def gif_palette(palette):
    return bytes(c for rgb in palette for c in rgb[:3])


def gif_image(width, height, x, y, indices, palette=None, interlaced=False, payload=None):
    flags = (0x81 if palette else 0) | (0x40 if interlaced else 0)
    descriptor = b"," + struct.pack("<HHHHB", x, y, width, height, flags)
    if palette:
        descriptor += gif_palette(palette)
    if payload is None:
        if interlaced:
            order = [row for start, step in ((0, 8), (4, 8), (2, 4), (1, 2))
                     for row in range(start, height, step)]
            indices = b"".join(indices[y * width:(y + 1) * width] for y in order)
        # An independent literal encoder resends Clear before each input index.
        codes = [item for index in indices for item in (4, index)] + [5]
        packed = bytearray((len(codes) * 3 + 7) // 8)
        for i, code in enumerate(codes):
            for bit in range(3):
                position = i * 3 + bit
                packed[position // 8] |= ((code >> bit) & 1) << (position % 8)
        payload = bytes(packed)
    blocks = b"".join(bytes([len(payload[i:i + 255])]) + payload[i:i + 255]
                      for i in range(1, len(payload), 255))
    # The first block contains one byte to split the earliest code sequence.
    return descriptor + b"\x02\x01" + payload[:1] + blocks + b"\0"


def gif_header(width, height):
    return b"GIF89a" + struct.pack("<HHBBB", width, height, 0x81, 0, 0) + gif_palette(PALETTE)


def gif_fixture():
    result = gif_header(WIDTH, HEIGHT) + b"!\xff\x0bNETSCAPE2.0\x03\x01\x02\x00\x00"
    for index, (width, height, x, y, delay, dispose, transparent) in enumerate(GIF_CONTROLS):
        result += b"!\xf9\x04" + struct.pack("<BHBx", (dispose << 2) | (transparent is not None),
                                                 delay, transparent or 0)
        result += gif_image(width, height, x, y, GIF_FRAMES[index],
                            GIF_LOCAL if index == 1 else None, interlaced=index == 1)
    return result + b";"


def independent_gif_payload(data, minimum):
    clear = 1 << minimum
    base = [bytes([index]) for index in range(clear)] + [None, None]
    table = base.copy()
    stream = int.from_bytes(data, "little")
    remaining_bits = len(data) * 8
    previous = None
    samples = bytearray()
    while True:
        width = min(12, max(minimum + 1, len(table).bit_length()))
        assert remaining_bits >= width
        code = stream & ((1 << width) - 1)
        stream >>= width
        remaining_bits -= width
        if code == clear + 1:
            assert remaining_bits < 8
            return bytes(samples)
        if code == clear:
            table = base.copy()
            previous = None
            continue
        if code == len(table):
            assert previous is not None
            phrase = previous + previous[:1]
        else:
            assert code < len(table)
            phrase = table[code]
        if previous is not None and len(table) < 4096:
            table.append(previous + phrase[:1])
        samples.extend(phrase)
        previous = phrase


def check_gif_written(path):
    data = path.read_bytes()
    assert data[:6] == b"GIF89a"
    assert struct.unpack_from("<HH", data, 6) == (WIDTH, HEIGHT)
    assert data[10] & 0x87 == 0x81 and data[11] == 0
    assert data[13:25] == gif_palette(PALETTE)
    assert data[25:44] == b"!\xff\x0bNETSCAPE2.0\x03\x01\x02\x00\x00"
    offset = 44
    for index, (width, height, x, y, delay, disposal, transparent) in enumerate(GIF_CONTROLS):
        assert data[offset:offset + 3] == b"!\xf9\x04"
        expected = ((disposal << 2) | (transparent is not None), delay, transparent or 0, 0)
        assert struct.unpack_from("<BHBB", data, offset + 3) == expected
        assert data[offset + 8] == ord(",")
        flags = 0x81 if index == 1 else 0
        assert struct.unpack_from("<HHHHB", data, offset + 9) == (x, y, width, height, flags)
        offset += 18
        if index == 1:
            assert data[offset:offset + 12] == gif_palette(GIF_LOCAL)
            offset += 12
        minimum = data[offset]
        offset += 1
        payload = bytearray()
        while data[offset] != 0:
            length = data[offset]
            payload.extend(data[offset + 1:offset + 1 + length])
            offset += length + 1
        offset += 1
        assert independent_gif_payload(payload, minimum) == GIF_FRAMES[index]
    assert data[offset:] == b";"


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
    inputs["extra.gif"] = inputs["headers.gif"] + b";"
    for index, frame in enumerate(GIF_FRAMES):
        inputs[f"gif-{index}.raw"] = frame
    interlace = bytes((7 * x + 3 * y + x * y) % 4 for y in range(17) for x in range(13))
    inputs["interlace.raw"] = interlace
    inputs["interlace.gif"] = gif_header(13, 17) + gif_image(13, 17, 0, 0, interlace, interlaced=True) + b";"
    # Early EOI with valid sub-block framing and a stream missing EOI.
    inputs["short-pixels.gif"] = gif_header(2, 1) + gif_image(2, 1, 0, 0, b"\0") + b";"
    inputs["missing-eoi.gif"] = gif_header(1, 1) + gif_image(1, 1, 0, 0, b"", payload=b"\x04") + b";"
    invalid_index = gif_header(1, 1)
    invalid_index = invalid_index[:10] + b"\x80" + invalid_index[11:19]
    inputs["bad-index.gif"] = invalid_index + gif_image(1, 1, 0, 0, b"\x02") + b";"
    large_gif = bytes((x // 8 + y) % 4 for y in range(LARGE_HEIGHT) for x in range(LARGE_WIDTH))
    inputs["large-gif.raw"] = large_gif
    inputs["large.gif"] = (gif_header(LARGE_WIDTH, LARGE_HEIGHT)
                           + gif_image(LARGE_WIDTH, LARGE_HEIGHT, 0, 0, large_gif)
                           + gif_image(129, 71, 23, 41, bytes(129 * 71))
                           + b";")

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
    gif = output.parent / "gif-output.gif"
    check_gif_written(gif)
    print("gif-output.gif: control blocks, palettes, sub-blocks and raw indices match")
    if external:
        import PIL
        from PIL import Image

        with Image.open(corpus / "headers.gif") as reference, Image.open(gif) as actual:
            assert reference.n_frames == actual.n_frames == len(GIF_CONTROLS)
            assert reference.info["loop"] == actual.info["loop"] == 2
            for index, (width, height, x, y, delay, disposal, _) in enumerate(GIF_CONTROLS):
                reference.seek(index)
                actual.seek(index)
                assert actual.info["duration"] == delay * 10
                assert actual.disposal_method == disposal
                assert actual.dispose_extent == (x, y, x + width, y + height)
                assert actual.convert("RGBA").tobytes() == reference.convert("RGBA").tobytes()
        with Image.open(corpus / "interlace.gif") as image:
            assert image.tobytes() == (corpus / "interlace.raw").read_bytes()
        ffmpeg = subprocess.check_output(["ffmpeg", "-version"], text=True).splitlines()[0]
        print(f"{ffmpeg}: composited RGBA and indexed APNG frames verified")
        print(f"Pillow {PIL.__version__}: APNG controls, GIF interlace and GIF playback verified")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    if command == "generate" and len(args) == 1:
        generate(Path(args[0]))
    elif command in ("verify", "verify-external") and len(args) == 2:
        verify(*map(Path, args), external=command == "verify-external")
    else:
        sys.exit("use generate DIRECTORY or verify/verify-external CORPUS ENCODED")
