# Netpbm and QOI admission

[Issue #38](https://github.com/alex-1974/imageio-d/issues/38) qualifies two
independent exchange paths against the [format admission gate](FORMAT_ADMISSION.md)
on the `51ccec8` baseline. Netpbm serves tools that exchange masks or native
numeric samples with an explicit range. QOI serves tools that exchange
lossless RGB or straight RGBA images. The clean-package consumer reads
fixtures, compares native samples and windows, exports the images and
reopens each export with an independent reader.

## Netpbm

| Direction | Admitted representation and transfer |
|---|---|
| Read P4 | One bitmap, packed most-significant bit first. Rows are byte-aligned and preserve PBM polarity (1 black, 0 white). Crops start at bit 7 of the output row. Unused bits at row ends are cleared. |
| Read P5/P6 | One top-down interleaved gray or RGB image. Maxval 1–255 uses one byte per sample, and 256–65535 uses big-endian two-byte samples. The original codes and Maxval are retained. The whole-image reader checks every sample against Maxval. Region reads check the returned samples. |
| Write P4 | UInt8 storage containing packed one-bit gray rows, with native PBM polarity. Output row padding bits are cleared. |
| Write P5/P6 | UInt8 gray/RGB or big-endian UInt16 gray/RGB, with the corresponding Maxval range. A zero option selects the maximum of the bit depth. The writer validates sample values and preserves them without rescaling. |

The probe recognizes P1–P7 as the Netpbm family. The reader admits P4–P6.
Plain P1/P2/P3 require a text raster parser and PAM P7 introduces broader
tuple and alpha semantics. Both are deferred to their own admission.
Concatenated images are also deferred. These cases are reported as
`unsupportedRepresentation`.

The parser accepts ASCII decimal fields with whitespace and header comments.
The final field is followed by one whitespace byte, or by an immediately
adjacent comment terminated by CR or LF. The first raster byte may itself
be whitespace or `#`. Writers emit LF-separated minimal headers. Inspection
checks the layout and exact extent, including large dimensions, then returns
the variant, Maxval and row geometry. It performs no sample scan. Netpbm
variants with external colour conventions retain their raw sample codes and
carry no inferred transfer function. Header comments are outside the
metadata inventory and transfer API.

Specifications are the official Netpbm [PBM](https://netpbm.sourceforge.net/doc/pbm.html),
[PGM](https://netpbm.sourceforge.net/doc/pgm.html),
[PPM](https://netpbm.sourceforge.net/doc/ppm.html) and
[PAM](https://netpbm.sourceforge.net/doc/pam.html) format pages. The
implementation and synthetic fixtures are MIT-licensed with this repository
and contain no third-party image assets.

## QOI

| Direction | Admitted representation and transfer |
|---|---|
| Read | QOI 1.0, big-endian dimensions and declared RGB or RGBA UInt8 output. The decoder accepts all six chunk forms, including channel wraparound, index lookup and runs across rows. The stream must end at the exact pixel count with the eight-byte marker. |
| Write | UInt8 RGB or straight RGBA. The writer uses index, run, diff, luma and explicit RGB/RGBA chunks when applicable. It emits the selected colour-space code, the corresponding channel count and the required end marker. |

The QOI channel declaration selects output layout while all packet types
update the complete decoder state. A three-channel output exposes RGB and a
four-channel output exposes straight alpha in component 3. The header's sRGB
or linear declaration is exposed through `qoiColorSpace` and the RGB transfer
metadata. Sample bytes remain in their encoded transfer. Inspection checks
framing and the minimum possible payload extent. Packet completeness is
verified by the reader. A QOI window scans the complete stream, including
packets after the window, while retaining only the requested rows and columns.

The format is the [QOI 1.0 specification](https://qoiformat.org/qoi-specification.pdf),
dated 2022-01-05 and published under CC0. The independent implementation
and synthetic fixtures use the repository's MIT licence. QOI packet state
depends on this container's image order and pixel representation. It stays
in the ImageIO format module, with no additional runtime dependency or
general-purpose compression API.

## Access, limits and failure behavior

Both formats use the common signature-probed slice, staged file and
sequential reader APIs. Direct `ByteSource` decoding remains TIFF-only.
Successful native reads own their output independently of the encoded slice.
The common defaults are 64 MiB of encoded input, 128 MiB of returned samples,
and 64 Mi pixels. For Netpbm the pixel budget covers the requested region.
For QOI it covers the entire image. QOI uses a fixed 64-entry pixel table,
and both readers need only the returned sample allocation beyond fixed
state. Typed failures cover truncated payloads, malformed fields or chunks,
out-of-budget requests and invalid windows. Failed reads publish no pixels.

Both writers accept noncompact source rows and support sink or atomic file
output. They check encoded budgets before publishing bytes and preserve
the count from short sinks. They share the loss policy for caller-declared
unmapped metadata and report discarded metadata when loss is allowed. The
Netpbm writer allocates an exact output buffer. QOI allocates at most the
smaller of the output budget and the worst-case encoding size, and passes
only the populated prefix to the sink.

## Independent qualification

The [corpus manifest](../../tests/format-admission/netpbm-qoi/corpus.sha256)
pins the independently generated P4–P6 headers, odd-width bitmaps,
non-full-range samples, Maxval boundaries, all QOI packets and invalid
inputs. The suite compares native Netpbm bytes to its generated reference
and decodes the writer's QOI packets with a separate Python oracle. Tests
cover comments, ownership, offset windows, short I/O, metadata policy,
overflow, limits, and stream completeness. Every strict prefix and
128 seeded changes per seed image run in PR CI. The extended profile runs
4,096 changes per seed image and records the seed for reproduction.

Netpbm 11.13.3 independently read all six Netpbm outputs through
`pnmtoplainpnm`, preserving Maxval and each numeric sample. ImageMagick
7.1.2-31 independently decoded all four QOI outputs to exact RGB/RGBA bytes.
These external tools are evidence-only dependencies.

The [admission workflow](../../.github/workflows/netpbm-qoi-admission.yml)
builds the clean Git archive with DMD 2.111.0 and LDC 1.41.0, using DUB
1.40.0 and locked package selections. The codec-selection consumer checks
availability and linked implementation symbols for all profiles.

```sh
python3 tools/check-format-admission.py --suite netpbm-qoi --compiler dmd \
    --cell dmd-2.111.0 --output evidence/format-admission/netpbm-qoi-dmd
python3 tools/check-format-admission.py --suite netpbm-qoi --compiler ldc2 \
    --cell ldc-1.41.0 --extended --output evidence/format-admission/netpbm-qoi-ldc
python3 tests/format-admission/netpbm-qoi/corpus.py verify-external \
    evidence/format-admission/netpbm-qoi-ldc/corpus evidence/format-admission/netpbm-qoi-ldc/encoded
```

## Performance

The LDC suite measures a 1025×769 RGB image, a non-origin 129×70 window and
memory-sink export. Each workload warms up once and measures 24 optimized
calls in each of three processes. Time and peak RSS are recorded as
observations, without CI timing thresholds. Compilation, fixture loading
and independent comparisons are outside the timed interval. Peak RSS
includes setup and the sink's output copy.

A complete read reconstructs 2,364,675 sample bytes. Netpbm copies and
validates only the window's 27,090 bytes. QOI scans the full stream and
retains the same 27,090 bytes, avoiding a full-image output allocation.
The QOI read fixture uses literal RGB packets. The writer measurement uses
the same sample values, including repeated pixels, and exercises packet
selection.

Local medians on Linux x86-64, Intel Core i7-9750H, LDC 1.41.0 and DUB 1.40.0.

| Workload | Median ms/call | Median peak RSS KiB |
|---|---:|---:|
| Netpbm whole read | 0.873 | 29288 |
| Netpbm window | 0.013 | 9476 |
| Netpbm write | 1.747 | 20284 |
| QOI whole read | 7.432 | 30112 |
| QOI window | 5.828 | 10132 |
| QOI write | 4.404 | 21788 |

The PPM baseline and QOI export encode the same 2,364,675 sample bytes into
2,364,691 and 199,962 bytes respectively for this repeated-pixel fixture.
