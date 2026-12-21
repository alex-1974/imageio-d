# Animation admission

[Issue #39](https://github.com/alex-1974/imageio-d/issues/39) separates
timeline-bearing animation frames from TIFF directory pages and
resolution variants. The implementation uses the `93f2063` baseline and
the [format admission gate](FORMAT_ADMISSION.md). The consumer inspects an
animation, loads a native frame rectangle for processing and exports a
sequence that an independent player can reopen.

## APNG reading

- Read non-interlaced, 8-bit RGBA and 8-bit indexed APNG. Indexed samples
  carry the shared PLTE table with tRNS alpha values and retain their
  original indices. RGBA remains byte-interleaved with straight alpha.
- Preserve the frame rectangle relative to its canvas, raw rational delay,
  disposal, blend and total play count. A zero denominator uses the APNG
  time base of 100. A zero play count denotes indefinite playback.
- Accept both a default PNG image included as frame zero and a separate
  default image excluded from the sequence. `inspectAnimation` identifies
  the latter. The still-image API remains the way to read the default image.
- Scan and validate framing, CRCs, declared frame count, chunk order and
  contiguous sequence numbers, including data for frames after the request.
  Deflate and native sample validation apply to the selected frame.
  Empty or incomplete frame data, out-of-bounds rectangles, invalid palette
  indices and malformed control fields return typed errors.
- Return only the selected owned region with its canvas-relative origin.
  The consumer applies blend and disposal to its own canvas if it wants
  presentation pixels. A transparent index, a source blend, and a
  previous-frame disposal remain independent pieces of information.
- Byte slices hold the complete encoded file. No decoded frame table,
  existing canvas, previous frame or list of regions is retained. The
  selected compressed payload and filtered rows are charged to the scratch
  budget. Returned samples have their own output and pixel budgets.

## APNG writing

- Write the same two native sample layouts from caller-provided row pitches.
  The first frame supplies the default PNG image and covers the canvas.
  Later frames may be partial, with explicit disposal, blend and delays.
  The writer uses one palette across indexed frames. An excluded poster,
  Adam7, lower-bit packed indices, other PNG colour types and complete
  ancillary transfer are deferred.
- The provider yields one frame at a time in index order. A caller can
  reuse a single sample buffer. The writer emits the PNG header, frame
  control and compressed chunks incrementally, and reuses filtered and
  compressed buffers across frames. No complete animation is staged in
  memory by the format writer.
- The output budget covers signature and all chunk framing, including
  sequence numbers and checksums. A later source or sink error reports
  prior accepted bytes and can leave a sink prefix. The atomic file path
  preserves an existing destination when a frame is rejected. Declared
  unmapped metadata is rejected by default and reported as discarded when
  allowed.

Both directions use the PNG build family. The `pngAnimation` capability
profile describes the sequence API. Defaults cap animations at 4,096 frames,
and reads also share the 64 MiB input, 128 MiB scratch and output, and 64 Mi
pixel limits. The pixel budget applies to the selected frame's native
area. A large canvas does not require allocation when reading a small
frame. Composition and playback timing policy belong to the consumer.

The normative APNG reference is the
[PNG Third Edition recommendation, animation information](https://www.w3.org/TR/2025/REC-png-3-20250624/).
The repository's implementation and generated fixtures are MIT-licensed.
PNG filtering reuses ImageIO code. CRC and zlib are supplied by the
published compression-d dependency. There are no additional runtime
dependencies.

## GIF reading

- Read GIF87a/89a with global or local colour tables, native palette
  indices, and both sequential and interlaced rows. An interlaced frame is
  returned in top-down logical row order. The active palette preserves
  the transparent entry as straight RGBA with alpha zero. The sequence
  exposes the global background and native NETSCAPE/ANIMEXTS repeat count.
- Validate image rectangles, graphics controls, palette bounds, image-data
  sub-blocks and the trailer. The GIF frame count comes from the inspected
  image descriptors. A missing trailer, extra resource bytes, an invalid
  selected index, excess frames and invalid LZW data return typed errors.
- Decode only the requested frame. Its joined LZW payload is charged to
  the scratch budget, and its owned indices to the output and pixel
  budgets. Compression state is fixed-size. Interlace passes write
  directly into their output rows without accumulating another frame.
- Plain Text rendering, user-input-dependent timing and external tables
  are deferred. The consumer controls optional presentation composition.

## GIF writing

- Write GIF89a using native UInt8 indexed rows, a global table of 2–256
  entries (a power of two), and optional local tables. A table supports one
  fully transparent index with other entries opaque. Rendering semantics
  use source for opaque frames and over for frames with a transparent index.
- Preserve partial frame rectangles, the logical-screen background,
  disposal and delays representable in whole centiseconds. A requested
  play count of one omits the repeat extension and zero repeats indefinitely.
  For counts from 2 through 65,536, the stored repeat count is total plays
  minus one. Writes use sequential row order.
- Use the common provider, scratch, output-budget and atomic file contracts.
  The writer retains at most one frame's compact rows and LZW output.
  It emits length-prefixed sub-blocks and preserves partial sink byte
  counts. The caller decides how to handle metadata outside these controls.

[GIF89a Appendix F](https://www.w3.org/Graphics/GIF/spec-gif89a.txt) defines
the GIF packet encoding. The allocation-free GIF LZW implementation
belongs to compression-d. DUB pins the CI-qualified
[compression-d commit](https://github.com/alex-1974/compression-d/commit/0135b00d560d4387a2345dfccaa4bb0f7f1d9d67)
on top of its published v0.3.0 baseline. The GIF-specific family exposes
`gifAnimation`. Still-image consumers can select other codec families and
retain GIF structure inspection. No GIF codec code is duplicated in ImageIO.

## Qualification

The [corpus manifest](../../tests/format-admission/animation/corpus.sha256)
pins independently generated RGBA and indexed animations, split data
chunks, nonzero PNG row filters, a separate poster, GIF partial frames,
interlaced rows and sub-block boundaries.
Tests cover raw frame rectangles, transparency, timing, all three APNG
disposals, both blend operations, provider reuse, short writes, atomic
publication, owned sample lifetime and selected-frame limits. Wrong frame
counts, sequence gaps, invalid rectangles, checksums, truncated payloads and
out-of-range palette indices are rejected.

The independent Python writer oracle verifies all raw frame bytes, header
fields, controls, CRCs, palettes and sequence numbers. FFmpeg 8.1.2-2ubuntu2
independently renders both APNG outputs and matches the expected composited
frames. Pillow 12.3.0 independently checks APNG timing and controls and
matches both the interlaced GIF fixture indices and the output GIF
playback against an independent GIF fixture. The Python oracle also parses
GIF controls and palettes and separately decodes the writer’s LZW stream. FFmpeg supplies the indexed APNG
presentation check because Pillow renders indexed disposal-to-background
with palette entry zero in this fixture.

The [animation admission workflow](../../.github/workflows/animation-admission.yml)
uses a clean package archive, DMD 2.111.0, LDC 1.41.0 and DUB 1.40.0.
The short profile checks every strict prefix and 128 seeded changes per
seed image. Scheduled runs check 4,096 changes per seed image and publish
the seed, toolchain, logs and receipts.

```sh
python3 tools/check-format-admission.py --suite animation --compiler dmd \
    --cell dmd-2.111.0 --output evidence/format-admission/animation-dmd
python3 tools/check-format-admission.py --suite animation --compiler ldc2 \
    --cell ldc-1.41.0 --extended --output evidence/format-admission/animation-ldc
python3 tests/format-admission/animation/corpus.py verify-external \
    evidence/format-admission/animation-ldc/corpus evidence/format-admission/animation-ldc/encoded
```

The optimized LDC benchmark measures a full 513×257 first frame, a
129×71 non-origin second frame and a provider-backed export of both frames.
Three processes warm up and measure 24 calls each. Latency and process
peak RSS include the decoder or sink work but exclude fixture generation.
The complete slice is scanned in either read workload. Decoded sample
storage falls from 527,364 to 36,636 bytes when selecting the partial frame.

Local medians on Linux x86-64, Intel Core i7-9750H, LDC 1.41.0 and DUB 1.40.0.

| Workload | Median ms/call | Median peak RSS KiB |
|---|---:|---:|
| Decode first frame | 3.049 | 14328 |
| Decode partial frame | 0.243 | 6200 |
| Encode both frames | 10.872 | 7780 |

Each read scans the same 2,150 encoded bytes and decodes one zlib stream.
The provider-backed writer encodes 564,000 native sample bytes into a
4,688-byte animation for this repeated-colour fixture.

The GIF workloads use a 513×257 four-colour canvas and a 129×71 update.
The read selects the full first frame from a 106,219-byte independent
literal stream. Its output is 131,841 indices. The writer emits 4,101
bytes for 141,000 input indices across both frames.

| GIF workload | Median ms/call | Median peak RSS KiB |
|---|---:|---:|
| Decode first frame | 4.018 | 8052 |
| Encode both frames | 0.699 | 8128 |
