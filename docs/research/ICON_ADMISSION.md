# ICO and ICNS admission

[Issue #40](https://github.com/alex-1974/imageio-d/issues/40) qualifies
alternate desktop icon representations against the
[format admission gate](FORMAT_ADMISSION.md). The implementation starts
from `2dad0e0`. The consumer lists the resource, decodes a chosen size or
scale into native samples, and exports an explicitly ordered set for an
independent icon reader. The icon API is separate from the animation
timeline and TIFF directory/overview APIs.

## ICO reading

| Payload | Native output and metadata |
|---|---|
| 4-bit and 8-bit `BI_RGB` DIB, Windows 40-byte information header | Top-down original palette indices. Four-bit rows stay MSB-first with tight packing. The output also carries the RGB palette and a separate top-down, tightly packed 1-bit AND mask. |
| 32-bit `BI_RGB` DIB, same header | Straight RGBA when at least one stored alpha sample is nonzero. All-zero fourth bytes select legacy RGB. The AND mask stays separate in either case. |
| Complete non-interlaced UInt8 RGBA PNG | The PNG codec returns owned RGBA rows and alpha signaling. The entry carries no additional AND mask. |

ICO dimensions are 1–256 pixels per axis. The directory uses zero for
256. Directory offsets may be unsorted or contain gaps. The reader
rejects payloads intersecting the directory or one another, including
aliased intervals, and publishes every other structurally valid entry
with its own status. A DIB's positive height includes both its XOR image
and AND mask. The reader checks the double height, declared pixel size
and row extents, reverses bottom-up rows, and clears only unused packing
bits. Both planes are DWORD-aligned on disk. The mask is one where the
legacy operation retains the destination before applying XOR. The caller
can apply the equivalent presentation semantics where appropriate.
Read results remain independent of the encoded slice.

Microsoft documents the
[directory and double-height bitmap](https://devblogs.microsoft.com/oldnewthing/20101018-00/?p=12513),
[palette and mask rendering](https://devblogs.microsoft.com/oldnewthing/20101019-00/?p=12503),
[32-bit alpha convention](https://devblogs.microsoft.com/oldnewthing/20101021-00/?p=12483),
and [embedded PNG layout](https://devblogs.microsoft.com/oldnewthing/20101022-00/?p=12473).
The scope defers other DIB headers, 1-bit monochrome XOR/AND operations,
16-bit, 24-bit, bitfields, RLE, top-down DIB storage and omitted masks.
CUR hotspots and ANI timelines have separate semantics and stay outside
this gate.

## ICO writing

Write the same DIB bit widths from native palette indices, RGB, or
straight RGBA, with an explicit AND mask. The RGBA writer requires a
nonzero alpha sample because all-zero alpha has legacy RGB meaning in
this container. Fully transparent RGBA can be exported through a PNG
entry. The writer emits compact headers, bottom-up aligned planes and
zero padding. Caller-owned source rows may include their own larger
stride. For PNG entries, pass a complete encoded non-interlaced RGBA8
PNG. The builder checks chunk framing, CRCs, dimensions and static
representation, and preserves the payload byte for byte. It leaves
zlib and per-pixel validation to selected-entry decoding.

## ICNS reading and writing

The qualified ICNS payload is a static non-interlaced RGBA8 PNG stored
in one of the following slots. Dimensions below describe stored pixels.

| Scale | Slots |
|---|---|
| 1× | `icp4` 16, `icp5` 32, `icp6` 64, `ic07` 128, `ic08` 256, `ic09` 512 |
| 2× | `ic11` 32, `ic12` 64, `ic13` 256, `ic14` 512, `ic10` 1024 |

Inspection reports the four-character type, physical size, scale and
payload extent by index. Covered slots validate their embedded PNG
dimensions. The writer accepts one entry per slot. Equal pixel sizes
at different scales use distinct slots. The ICNS total length includes
the eight-byte file header and each chunk length includes its own
eight-byte header. Header lengths and bounds are validated before
processing any payload.

Apple describes [ICNS and high-resolution icon sets](https://developer.apple.com/library/archive/documentation/GraphicsAnimation/Conceptual/HighResolutionOSX/Optimizing/Optimizing.html)
and [container and embedded type distinctions](https://developer.apple.com/documentation/imageio/cgimagesourcegettype%28_%3A%29).
The byte-level slot mapping was checked against the
[Pillow ICNS reader](https://github.com/python-pillow/Pillow/blob/12.3.0/src/PIL/IcnsImagePlugin.py).
Legacy paired colour and mask chunks, such as `is32` and `s8mk`, use a
different colour-plane layout and mask association. A separate generated
pair is reopened with Pillow to qualify the deferral. Legacy RLE,
JPEG 2000, opaque chunks and auxiliary directories are reported by type
and extent and remain outside the decoded subset. Unknown or repeated
chunks stay individually visible during inspection.

## Bounds and transfer

Default inspection caps the directory at 1,024 entries and the encoded
slice at 64 MiB. Directory metadata is charged to scratch. Inspection
checks framing and PNG CRCs without decoding any entry. An ICO overlap
check sorts directory metadata and then restores file order. Pixel,
output and scratch budgets apply to the selected entry. An ICO DIB's
output budget includes the owned indices or RGB(A), palette and AND mask.
PNG decoding uses the existing PNG scratch and output accounting.
In-range unsupported entries and malformed payloads have explicit
per-entry errors. Malformed directory framing fails the entire operation.

The writer preflights all representations and encoded lengths before
emitting bytes. It borrows supplied PNGs, stages only the largest needed
DIB buffer, and charges planning and DIB staging to the scratch budget.
A short sink reports bytes already accepted. Atomic file publication
keeps the previous file if validation or writing fails. A caller that
omits entries or metadata declares this through `hasUnmappedMetadata`.
The default policy rejects that loss and an explicit allowance reports
discard. PNG entries preserve their own byte content. The container
does not transparently remap unknown entries.

ImageIO owns the directories, masks and row layouts. The implementation
reuses its own PNG decoder, BMP stride and byte-row code, transport-d
sinks and compression-d's PNG primitives. The fixtures and
implementation are MIT-licensed with this repository. No OS-specific
runtime dependency is required.

## Qualification

The [corpus manifest](../../tests/format-admission/icons/corpus.sha256)
pins independent fixtures for odd-width indexed rows, nonzero padding,
32-bit alpha and legacy RGB, unsorted ICO offsets, embedded PNG, multiple
ICNS scales and a legacy pair. Out-of-range and overlapping offsets,
bad lengths and dimensions, invalid palette indices, missing masks,
unsupported entries and CRC failures exercise typed errors. Every strict
prefix and a seeded set of changes are exercised per container.
Tests replay sink limits, metadata rejection and failed atomic replacement.

The independent byte-layout oracle checks every emitted directory, mask,
palette, pixel row, ICNS type and PNG payload. Pillow 12.3.0 independently
reopens indexed and RGBA ICO entries, embedded PNGs and all emitted ICNS
scale slots. It also reads the separate legacy ICNS input. The legacy ICO
test compares native RGB and AND data byte for byte. Pillow's ICO reader
uses the stored fourth byte as alpha even when all fourth bytes are zero,
so its composited rendering is outside that legacy comparison.

The [icon workflow](../../.github/workflows/icon-admission.yml) tests the
same corpus and clean archive consumer on Linux under DMD 2.111.0 and LDC
1.41.0, and on macOS and Windows under LDC 1.43.0. Linux uses DUB 1.40.0.
The portability cells use the compiler-bundled DUB and run correctness
checks without the Linux GNU-time measurements. The short profile checks
128 seeded changes per seed image and the extended profile checks 4,096.
The workflow uploads the fixture hashes, outputs, compiler and dependency
logs, and reproducible commands.

```sh
python3 tools/check-format-admission.py --suite icons --compiler dmd \
    --cell dmd-2.111.0 --output evidence/format-admission/icons-dmd
python3 tools/check-format-admission.py --suite icons --compiler ldc2 \
    --cell ldc-1.41.0 --extended --output evidence/format-admission/icons-ldc
python3 tests/format-admission/icons/corpus.py verify-external \
    evidence/format-admission/icons-ldc/corpus evidence/format-admission/icons-ldc/encoded
```

The optimized LDC runs measure mixed directory inspection, a selected
48×48 ICO DIB, a selected 512×512 ICNS PNG, and assembly of a five-entry
ICO or a three-entry ICNS in memory. Each process warms up once before
24 timed calls. Three process measurements report latency and peak RSS.
ICO reading validates the other entry framing and CRCs and decodes only
the selected native rows. ICNS PNG reading decodes just the selected PNG.
The writer reuses encoded PNG inputs, so its latency measures validation
and container assembly. PNG encoding itself is a separate workload.

Local medians on Linux x86-64, Intel Core i7-9750H, LDC 1.41.0 and DUB 1.40.0.
The deterministic input PNGs use stored DEFLATE blocks.

| Workload | Median ms/call | Median peak RSS KiB |
|---|---:|---:|
| ICO directory inspection | 0.519 | 4128 |
| ICO DIB read | 0.559 | 4460 |
| ICNS PNG read | 23.208 | 22380 |
| ICO assembly | 0.672 | 8048 |
| ICNS assembly | 0.025 | 4208 |
