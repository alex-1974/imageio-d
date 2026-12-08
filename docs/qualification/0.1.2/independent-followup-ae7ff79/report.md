# Independent targeted followup: imageio 0.1.2

Frozen candidate: `ae7ff79397a28436adde2860d82ff5db9a9f0ee9`.
Original reviewed candidate: `526cdf850cbb5ab744e1a3bb857753543004837e`.

**Original Predictor 2 and signed-input reproductions are corrected. One P2
malformed-SampleFormat guard gap remains. This is not full release approval.**

## Remaining finding

### [P2] An explicit invalid SampleFormat type zero bypasses rejection

Location in the frozen source: `source/imageio/tiff.d:1291–1292`,
`populateUnsignedSamples`.

`if (reference.type == 0) return true` uses the TIFF type as the absence
sentinel. A **present tag 339 with invalid type 0** therefore retains the
default `unsignedSamples=true` and bypasses both type and count validation.

In independent classic little-endian and BigTIFF big-endian mutations,
`inspect.ok`, `planRegion.ok` and `decodeRegion.ok` all return true,
`error=none`, and the region is labeled `u16`. This occurs with count 3
and with count 0. All four compiler endpoints reproduce it. These are
malformed tags; the finding does not assert that type-zero values have
valid signed semantics. It contradicts the new explicit malformed-format
rejection contract.

Distinguish tag presence from its declared type, then validate every present
SampleFormat tag. Add explicit type-zero and type-zero/count-zero regression
cases for both directory formats. A valid absent tag must continue to default
to unsigned.

Evidence: `fixtures/zero-sampleformat-type.tif`,
`fixtures/zero-sampleformat-type-and-count.tif`, their `*-big-be.tif`
counterparts, `followup-requests.json`, and each endpoint's raw/summary JSON.
The four named type-zero cases are the only unexpected outcomes.

## Predictor 2 and compact Deflate checks

- The **unchanged original** classic-LE and BigTIFF-BE UInt16 Predictor 2
  fixtures now reproduce every expected sample, including the original
  255→256 transition and non-origin crop.
- Additional zlib level-9 fixtures pass exact public-API comparisons for
  multi-strip reads and tile-seam/edge crops, LE/BE, UInt8/UInt16, three/four
  components, independent component carries and UInt16 wrap. A compressed
  strip without Predictor 2 also passes.
- Compact blocks are actually smaller than raw: the LE wrap strips are
  **32/24 encoded bytes versus 228/114 decoded bytes**; the BigTIFF-BE
  four-component strips are **36/26 versus 304/152**. Every block in all six
  added compressed cases is strictly smaller than its decoded size; sizes
  are retained in `compact-block-sizes.json`.
- The shortened uncompressed strip still returns `truncated` for every
  requested window touching it. The comparison is correctly restricted to
  compression 1. An unaffected strip need not fail; the negative control
  deliberately selects windows touching the shortened strip.
- Source inspection confirms both strip/tile callers pass sample width and
  file byte order. Their public decode guard admits only 8/16-bit depths,
  so the helper's non-byte branch is reached with two-byte samples.

## SampleFormat signature and count checks

The original one/three-component signed fixtures now return
`unsupportedLayout` from **both planning and decoding**. Explicit unsigned
SHORT arrays pass in external classic and inline BigTIFF forms. Valid absent
SampleFormat remains supported.

Mixed, floating, undefined and zero values; wrong counts; wrong nonzero type;
and **type SHORT/count zero** reject before a successful plan/decode.
Type SHORT/count zero rejects for both classic and BigTIFF. BigTIFF's maximum
64-bit count rejects without allocation/crash. A truncated external unsigned
array returns `sourceFailure` from both public operations.

Thus count-zero protection works when the declared type reaches validation;
the remaining issue is the earlier type-zero absence shortcut.

## Evidence, version and release boundaries

The original `consumer.d` is reused byte-for-byte, importing public `imageio`
and transport `MemorySource`. It is compiled against an exact **Git archive
at the requested SHA**, with explicitly selected installed dependency sources,
using `-i -O -g` with assertions/bounds enabled on Linux x86-64.

| Endpoint | Corrected native paths | Remaining type-zero issue |
| --- | --- | --- |
| DMD 2.111.0 | Pass | Reproduced |
| DMD 2.113.0 | Pass | Reproduced |
| LDC 1.41.0 | Pass | Reproduced |
| LDC 1.43.0 | Pass | Reproduced |

The small followup has **28 requested fixtures / 86 ROI or negative requests**
per endpoint, including eleven positive controls independently verified by
GDAL (1,188 source scalars), and **1,431 exact decoded ROI scalars per
endpoint**. GDAL reports no warnings. This does not rerun or certify the
new 91-case harness, the six-compiler matrix, or the wider research gates.

The frozen commit really tracks `matrix.log`, `staged-all-gates.log` and
`docs.log`; the earlier receipt-retention observation is corrected.
Qualification remains separated from publication. No hosted-CI, registry,
merge, tag, release, or deployed-consumer success is asserted here.

Sources, cases, raw output, summaries, compiler versions/commands and checksums
remain under this directory. `identity.json` records source/archive hashes;
`run-receipt.json` and `build-*.log` record the four compilations.
Reproduce with `python3 followup.py` then `python3 run.py` from this directory.
The generator is adapted from the original independent source, not the new
repository harness; `original_probe.py` preserves that source unchanged.

All review writes are under `/tmp/imageio-012-independent-review-followup-ae7ff79`.
No source/CI/git changes or DDox/full-matrix execution were performed.
