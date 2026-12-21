# BMP, packed DIB and TGA admission

[Issue #37](https://github.com/alex-1974/imageio-d/issues/37) qualifies
uncompressed bitmap exchange on `develop` against the
[format admission gate](FORMAT_ADMISSION.md). The implementation baseline is
`ce1d695`, including the reusable admission workflow. The consumer reads
an encoded resource into native rows, extracts a rectangular crop and
exports an image for a third-party reader. The package-archive consumer
uses the public ImageIO API. Pillow independently reopens exported files.

## Reading

| Container | Admitted representation | Inspection and sample contract |
|---|---|---|
| BMP | Windows 14-byte `BITMAPFILEHEADER` and 40-byte `BITMAPINFOHEADER`, one plane, `BI_RGB`, 24-bit BGR or 32-bit BGRX. Signed height chooses bottom-up or top-down storage. Four-byte row alignment and gaps before the declared pixel offset are supported. | Owned UInt8 RGB rows. Padding and the unused fourth byte are discarded. A zero file size or image size is accepted when the supplied bytes cover the required extent. Nonzero sizes are checked against framing and pixel extent. |
| Packed DIB | The same 40-byte information header and raster rules. Pixels start immediately after the header. | Same RGB contract as BMP. Select `ImageFormat.dib` explicitly. |
| TGA | Original TGA or TGA 2.0, uncompressed type 3 grayscale (8 bits) or type 2 true-colour (24-bit BGR, 32-bit BGRX or 32-bit BGRA). The reader handles the image ID and all four descriptor origins. | Owned UInt8 gray, RGB or RGBA rows. For eight attribute bits, the fourth byte is retained with unknown semantics when the extension is absent or declares type 2, straight for extension type 3 and associated for type 4. Types 0 and 1 return RGB. Zero attribute bits are BGRX. Select `ImageFormat.tga` explicitly. |

The admission follows Microsoft's [BITMAPFILEHEADER](https://learn.microsoft.com/en-us/windows/win32/api/wingdi/ns-wingdi-bitmapfileheader)
and [BITMAPINFOHEADER](https://learn.microsoft.com/en-us/windows/win32/api/wingdi/ns-wingdi-bitmapinfoheader)
definitions, and the [Truevision TGA File Format Specification 2.0](https://raw.githubusercontent.com/DEAKSoftware/Truevision-TGA/master/truevision-tga.pdf)
sections for image types, the descriptor, the footer and extension attribute
types. The implementation and generated fixtures are MIT-licensed with this
repository. No third-party image assets or additional runtime packages are
used.

The capability registry exposes each profile and reports 8 bits per returned
sample. `inspectImage` exposes the encoded pixel offset, row stride, stored
bits per pixel and both storage directions through `rasterStorage`.
`ImageRegionInfo.representation` exposes alpha signalling. Rows returned by
`readImage` and `readImageRegion` use a top-left logical origin. The readers
reorder byte channels and preserve raw values, including premultiplied samples
when signalled. Screen position, resolution, image ID, TGA extension fields
other than alpha, developer data and embedded colour information remain
outside the metadata inventory and transfer API for these formats.

All three codecs accept slices. BMP also uses the existing signature-probed
file and sequential staging paths with caller-provided encoded scratch.
DIB and TGA have no reliable fixed-prefix identity and require a format hint
on a slice. Range-source decoding remains TIFF-only. Inspection validates
pixel extent without allocating a sample buffer. A window copies only the
requested pixels and keeps no encoded input or scratch alive. Read cost
reports supplied encoded slice length and actual decoded/returned sample
bytes. It does not estimate transport traffic for an in-memory slice.

Defaults per operation are 64 MiB encoded input, 128 MiB returned samples and
64 Mi pixels for the requested image or window. Codec row extraction uses
no variable scratch allocation. Malformed fields and overlapping structural
offsets produce `malformedInput`. Missing bytes produce `truncatedInput`.
Input, output or pixel budgets produce `sizeLimit`; invalid windows
produce `invalidRegion`. Errors publish no sample storage. The checks cover
declared image size, signed dimensions, large row extents, offsets near the
32-bit limit, and TGA extension placement ahead of its footer.

BMP/DIB OS/2 and other Windows header variants, indexed bitmaps, 16-bit
pixels, bitfields/masks and compression remain deferred. TGA indexed colour,
16-bit source layouts, interleaving, RLE and new attribute types also remain
deferred. These require additional layout, metadata or codec evidence and
return `unsupportedRepresentation` in the current readers.

## Writing

| Container | Input and output |
|---|---|
| BMP / packed DIB | UInt8 RGB with caller-supplied row pitch. Default output is bottom-up 24-bit BGR. `BmpEncodeOptions` selects top-down order or a 32-bit BGRX layout with a zero unused byte. Row padding is zero-filled. Dimensions fit a positive signed 32-bit integer and the full encoded resource fits a 32-bit size. |
| TGA | UInt8 gray, RGB or straight RGBA with caller-supplied row pitch. TGA 2.0 output uses grayscale, BGR, optionally BGRX RGB storage, or 32-bit BGRA with an extension declaring straight alpha. `TgaEncodeOptions` selects the origin; top-left is the default. Dimensions fit 16-bit unsigned fields. An RGBA extension offset must fit 32 bits. |

`writeImage` accepts a byte sink and `writeImageFile` publishes atomically.
A full encoded output buffer is charged to `maximumOutputBytes`. There is
no additional variable scratch. Invalid geometry, truncated source rows,
unsupported sample layouts and undersized encoded budgets are reported
before the sink is called. Short writes return the accepted byte count.
A failed atomic replacement preserves the previous destination. Callers
mark omitted metadata through `hasUnmappedMetadata`; the common policy
rejects it by default and reports discard when explicitly permitted. TGA
associated and semantically undefined alpha are admitted for reading.
RGBA writing requires straight colour samples.

## Evidence

The [corpus manifest](../../tests/format-admission/bmp-tga/corpus.sha256)
pins the independently generated fixtures. They include odd widths with
nonzero BMP padding, both BMP/DIB row orders, TGA image IDs and all four
origins, TGA extension attribute variants, checked layouts and rejected
headers. Each of the 24 write combinations is compared byte for byte with
the independent Python layout oracle and reopened for exact native
samples. Pillow 12.3.0 separately reopened all 24 outputs and matched gray,
RGB or RGBA samples, including BMP/DIB BGRX and right-origin TGA.

The [admission workflow](../../.github/workflows/bmp-tga-admission.yml)
uses DMD 2.111.0 and LDC 1.41.0 with DUB 1.40.0 and the locked package
dependencies. It uploads build, corpus, robustness, correctness and
measurement receipts from a clean Git archive. The short profile checks
every strict prefix and 128 seeded changes per container. Scheduled runs
use 4,096 changes per container with the recorded seed. Each case must
either return a bounded, coherent region or fail without sample storage.
The codec-selection consumer checks both directions and the linked decoder
and encoder symbols for each DUB profile. Container parsing and byte
reordering belong to ImageIO, while byte access uses transport-d.

Run the suite and external reader from the repository root.

```sh
python3 tools/check-format-admission.py --suite bmp-tga --compiler dmd \
    --cell dmd-2.111.0 --output evidence/format-admission/bmp-tga-dmd
python3 tools/check-format-admission.py --suite bmp-tga --compiler ldc2 \
    --cell ldc-1.41.0 --extended --output evidence/format-admission/bmp-tga-ldc
python3 tests/format-admission/bmp-tga/corpus.py verify-pillow \
    evidence/format-admission/bmp-tga-ldc/corpus evidence/format-admission/bmp-tga-ldc/encoded
```

The LDC measurement uses the same RGB image at 1025×769 for both formats,
a 129×70 non-origin crop, and a memory sink for writing. Each process
warms up once and measures 24 optimized calls. Correctness comparisons and
fixture creation are outside the timed interval. The table shows local
medians of three processes per workload on Linux x86-64, Intel Core i7-9750H,
LDC 1.41.0. Peak RSS includes setup and retained input. These are observations
without a CI timing threshold.

| Workload | Median ms/call | Median peak RSS KiB |
|---|---:|---:|
| BMP whole read | 3.191 | 22620 |
| BMP window | 0.042 | 9324 |
| BMP write | 3.402 | 18896 |
| TGA whole read | 2.962 | 22464 |
| TGA window | 0.041 | 9388 |
| TGA write | 3.308 | 29372 |

The whole-read comparison baseline decodes 2,364,675 sample bytes. The
window decodes 27,090 bytes, about 87 times fewer, from the same resident
encoded slice. Decode amplification is 1.0 for either path. A write moves
the input into the encoded buffer, which a memory sink may copy again.
These comparisons cover the newly admitted uncompressed layouts.
