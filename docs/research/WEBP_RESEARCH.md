# WebP RIFF and native codec research

[Issue #41](https://github.com/alex-1974/imageio-d/issues/41) asks whether
WebP framing and native still-image pixel access belong in the ImageIO
boundary. The issue's research baseline is develop `600bb54`. The prototype
builds on `cb2f31b`, after the icon admission. Its reference workflows are
reading independently encoded stills into a native RGBA region and exporting
padded RGBA rows to a file that an external WebP implementation can open.
The corpus supplies these workflows for research. Public pixel admission
requires a named downstream consumer and representative inputs.

## Decisions by operation

| Operation | Decision and evidence boundary |
|---|---|
| RIFF inspection | Go for bounded technical inspection of one complete slice. Report VP8/VP8L still headers, VP8X canvas and feature flags, ALPH and ICCP/EXIF/XMP payload ranges, unknown chunk count and ANMF envelope count. Check declared sizes, padding, required chunk order, duplicate declarations, canvas and frame bounds. ANMF subchunks and compressed pixel data remain opaque. |
| RIFF writing | Go in the experiment for a single VP8L chunk, including the RIFF size and zero padding. Defer a general muxer until a consumer qualifies extended output. |
| VP8L reading | Go in the experiment for a simple still with one set of prefix codes, no color cache, and either identity or subtract-green transform. Accept simple and normal prefix tables, literals and bounded overlapping LZ77 copies. Return owned row-major straight RGBA UInt8, including exact RGB at alpha zero. Defer expanded transforms, caches, multiple code groups and public pixel release. |
| VP8L writing | Go in the experiment for a simple still with identity transform, fixed canonical literal trees, optional singleton alpha and a single write to `ByteSink`. Defer a compressed writer with adaptive codes and copies, and public pixel release. |
| VP8 reading | Defer pixel decode. The still header identifies keyframes and dimensions. Pixel parity would require a native Boolean range decoder, partitions, prediction, residual reconstruction, deblocking, and an independently defined YCbCr sample contract. |
| VP8 writing | Defer. In addition to a native bitstream encoder, a consumer needs to qualify quality and rate control, chroma handling and a lossy comparison metric. |
| External ALPH | Defer pixel reading and writing. A separate slice must qualify all relevant filters, the headerless VP8L alpha path, alpha association and an exact round trip including transparent pixels. |
| ICC, EXIF and XMP | Go for locations only. A transfer or writer gate must qualify each payload, ordering and duplicates, metadata-loss policy and an external reopen. Colour interpretation stays outside ImageIO. |
| Animation | Go for the canvas and ANMF envelope geometry and count. Defer reading and writing decoded frames until a separate gate proves frame subchunks, timing, disposal, blend, mixed VP8/VP8L, and bounded frame work and ownership. |

`inspectWebp` uses no heap storage and retains no input. Successful ranges
refer to the original slice, with RIFF padding excluded. This inspection
requires exact resource length, at most 64 MiB and 4,096 top-level chunks by
default. The pixel probes live in the archive test consumer. The common API
classifies the WebP signature with unavailable read/write capabilities.

## Specification, licensing and dependencies

[RFC 9649](https://www.rfc-editor.org/rfc/rfc9649.html) sections 2 and 3
specify the container and lossless syntax. [RFC 6386](https://www.rfc-editor.org/rfc/rfc6386.html)
sections 7–15 describe VP8 frame reconstruction through deblocking.
ImageIO source was written from those specifications. The test corpus is
generated from repository-owned synthetic samples. No reference codec code
or external fixture artwork is incorporated.

The independent test oracle is Pillow 12.3.0 with libwebp 1.6.0. Upstream
libwebp carries BSD-style copyright terms and an additional Google patent
grant with defined coverage and conditions. Review those terms again when
admitting a production codec. See [COPYING](https://github.com/webmproject/libwebp/blob/v1.6.0/COPYING)
and [PATENTS](https://github.com/webmproject/libwebp/blob/v1.6.0/PATENTS).
There is no new runtime dependency under [ADR 0001](../adr/0001-pure-d-native-direction.md).

ImageIO owns RIFF and feature orchestration. The prototype reuses
`compression.bitstream.BitReader` and `compression.huffman.HuffmanTable!9`
and uses `transport.ByteSink`. Its decode cost is linear in encoded bytes
and pixels, with fixed-size prefix workspaces and one RGBA output buffer.
Writing scans the alpha channel, then emits 3 or 4 literal bytes per pixel
plus framing and prefix tables. The writer holds one exact-size encoded
buffer before passing it to the sink.

With up to 2,048 color-cache entries, VP8L needs a green alphabet of up to
2,328 symbols. The existing generic table allows 288. If a consumer admits
cache-enabled VP8L, request a caller-owned generic canonical table in
compression-d supporting 2,328 symbols, 15-bit codes, bounded root lookup
and explicit zero-bit singleton trees. Require oversubscription, truncation,
singleton and maximum-alphabet fixtures. Compare build time, decoding
throughput and workspace size against the current 288-symbol implementation
on existing Deflate workloads. Leave WebP-specific cache hashing, distance
mapping and transforms with the codec. The current reader can qualify its
scope with the locked compression-d revision.

Put production VP8L and VP8 pixel coding behind separate capabilities in a
native codec library once a consumer justifies that dependency. Keep the
VP8 Boolean coder and block reconstruction with that library until a second
consumer demonstrates a reusable compression primitive. Track admission
separately for VP8L decoding, adaptive lossless encoding and lossy work.

## Read and write verification

The [admission corpus](../../tests/format-admission/webp-research/) generates
libwebp inputs with identity and subtract-green streams, and separately
constructs short LZ77 streams with near and linear distance codes. The
oracle verifies the LZ77 fixtures before the D executable checks exact
samples. Unsupported transforms, color cache, multiple prefix groups,
VP8, extended metadata and animation are checked separately.

The writer accepts straight RGBA with explicit row stride and produces simple
VP8L. Tests include varying alpha, opaque alpha and fully transparent stored
RGB, padded rows, exact output budgets, a short source and a short sink.
Both the prototype and the external oracle reopen the results and compare
every sample. Successful reads own their pixels and failures return empty
storage. Tests cover strict prefixes, semantically truncated payloads and
back-references before the first pixel. The suite limits mutation runs to
the seed image's input, pixel and output sizes, logging completed and
rejected cases. The default read limits are 64 MiB encoded, 128 MiB returned
and 64 Mi pixels. This subset has fixed auxiliary workspaces. The writer
rejects dimensions outside 1–16,384 and preflights its output budget.

## Reproducing the evidence

On Linux with DUB 1.40.0, GNU time and the pinned Pillow oracle:

```sh
python3 -m pip install --only-binary=:all: Pillow==12.3.0
python3 tools/check-format-admission.py --suite webp-research --compiler dmd \
    --cell dmd-2.111.0 --output evidence/format-admission/webp-dmd
python3 tools/check-format-admission.py --suite webp-research --compiler ldc2 \
    --cell ldc-1.41.0 --output evidence/format-admission/webp-ldc --extended
```

[WebP research admission](../../.github/workflows/webp-research-admission.yml)
runs the archive consumer with DMD and LDC. PRs run 128 mutations per
compiler. Scheduled CI runs 4,096 per compiler with the run number as seed.
Each receipt records source, compiler and dependency revisions and corpus
hashes. The LDC job records three runs of 24 warmed memory operations for
inspection, decode and encode of a 257×193 RGBA image with high entropy.
The logs record elapsed nanoseconds and peak RSS. The oracle also reopens the same opaque gradient encoded by each writer.

On the local Linux x86-64 LDC 1.41.0 run (Intel Core i7-9750H), the median
decode was 6.87 ms and 7,912 KiB process peak RSS. The median encode was
1.18 ms and 8,016 KiB process peak RSS. RIFF inspection took about 1.2 µs
for a batch of 24 header-only operations, close to the timer resolution.
For the 198,404-byte RGBA noise input, the prototype produced 198,458 bytes
and libwebp 198,498 bytes. For the opaque gradient, the prototype produced
148,852 bytes and libwebp 84 bytes. The fixed trees are useful for format
interoperability evidence. Compression efficiency on correlated data
requires a separate encoding decision.
