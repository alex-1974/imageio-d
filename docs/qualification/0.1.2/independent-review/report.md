# Independent focused imageio 0.1.2 review

Candidate: `526cdf850cbb5ab744e1a3bb857753543004837e`.
Baseline: v0.1.1, peeled commit `88557e30449524091fd72a90e7457b34c48d46d7`.
Repository: `/home/alexander/Dokumente/ChatGPT/imageio-0.1.2-readiness`.

**Two findings: one native-value corruption issue and one unsupported-sample
classification issue become reachable for multi-component inputs. This is a
focused review, not full release approval.**

## Findings

### [P1] Newly resolved UInt16 component depths expose incorrect Predictor 2 reconstruction

Location: `source/imageio/tiff.d:1274` (new depth admission), reached from
`:596` / `:666`; existing reconstruction at `:847` and `:1338–1353`.

A valid 3×2, three-component UInt16 TIFF with uniform `[16,16,16]`, zlib
Deflate and Predictor 2 now returns `ok=true`, `error=none`, but the second
pixel's first component is **0 instead of 256**. The first pixel contains 255;
its stored horizontal difference is 1. `applyPredictor` adds each byte
separately, losing the carry between the two bytes of a UInt16 component.
The non-origin ROI `[1,0,2,2]` likewise begins with 0 instead of 256.

Reproduced with classic little-endian and BigTIFF big-endian files on DMD
2.111.0 / 2.113.0 and LDC 1.41.0 / 1.43.0. GDAL independently reconstructs
every scalar exactly. Stored Deflate blocks deliberately keep encoded size
above decoded size, isolating this finding from the existing strip byte-count
guard. The generated TIFF is not produced by imageio's writer.

v0.1.1 rejects these same multi-component files with `unsupportedLayout`;
the candidate accepts them and silently corrupts samples. A single-component
control reproduces the bad arithmetic in both revisions: the primitive is
pre-existing, while its reachability for the newly fixed component arrays is
the candidate regression. The tile path calls the same helper at `:1137`
(source-inspected; these Predictor 2 reproductions use strips).

Required correction: reconstruct horizontal differences at the component
sample width, respecting file byte order, and add an external/public-path
carry-boundary regression. The released readiness contract explicitly lists
UInt16 and Predictor 2, so success with these wrong native values is material.

Evidence: `fixtures/classic-le-u16-c3-predictor2.tif`,
`fixtures/big-be-u16-c3-predictor2.tif`, `oracle.json`, `oracle.log`, and each
endpoint's `*.summary.json` (`first_mismatch`).

### [P2] Newly accepted signed component arrays are silently labeled unsigned

Location: `source/imageio/tiff.d:1274` (new depth admission), in combination
with the IFD switches at `:554` / `:636` and unsigned output selection at
`:858` / `:1159`.

The valid three-component Int16 fixture declares BitsPerSample
`[16,16,16]` and TIFF SampleFormat tag 339 `[2,2,2]`. The candidate returns
success and `ImageRegionInfo.sampleFormat == u16`; source values -1, -32768
and -32767 therefore appear as 65535, 32768 and 32769 to an ordinary typed
consumer. The byte payload is retained, but neither inspection nor the region
preserves the signed representation. Both IFD parsers ignore tag 339.

GDAL confirms the signed values. All four compiler endpoints agree.
v0.1.1 rejects this same multi-component fixture; its one-component signed
control is already mislabeled in both revisions. As above, the underlying
omission predates this patch, but resolving component depths expands its
silent-success domain. The released subset is UInt8/UInt16, so signed input
must be rejected explicitly unless a separately admitted signed contract is
implemented. This does not require adding signed support to the hotfix.

Evidence: `fixtures/classic-le-i16-c3.tif`, the signed GDAL checks in
`probe.py` / `oracle.json`, and `signed_misclassified: true` in every
candidate endpoint summary.

## Public API and ROI/layout checks

Read repository AGENTS/README/ROADMAP/RESEARCH, the relevant linked canonical
workspace rules, actual `v0.1.1..HEAD` source/test/harness/documentation diff,
and the 0.1.2 qualification documents and local receipts.

`consumer.d` imports only `imageio` and public transport `MemorySource` for
the library interaction. It was independently compiled from exact Git source
archives with `-i -O -g`, assertions/bounds enabled, on Linux x86-64:

| Candidate endpoint | Observed findings | Other focused checks |
| --- | --- | --- |
| DMD 2.111.0 | P1, P2 reproduced | Passed |
| DMD 2.113.0 | P1, P2 reproduced | Passed |
| LDC 1.41.0, frontend 2.111.0 | P1, P2 reproduced | Passed |
| LDC 1.43.0, frontend 2.113.0 | P1, P2 reproduced | Passed |

These are the floor/upper endpoints of the documented controlled matrix,
not an independently asserted universal minimum or current-global-latest
support promise. No full compiler/fixture/research matrix was rerun.

The independent corpus contains 19 small fixtures, 59 requests per endpoint,
plus four invalid-ROI requests per endpoint. Six uncompressed native-layout
fixtures pass 20 ROIs / 566 exact scalar comparisons per endpoint, covering
non-symmetric UInt16 bytes, both byte orders, classic/BigTIFF, two/three/four
components, inline SHORT/LONG/LONG8 offset/count forms, multi-strip crops,
tile seams, edge pixels, origins, row/sample/plane strides and planned/actual
decoded sizes. GDAL independently verifies 11 positive/control fixtures,
495 source scalar values. Mixed/zero/unsupported depths, wrong depth count
and type, huge depth count, truncated external depths, and unsupported planar
layout fail without a crash. Zero-sized, out-of-bounds and very large-origin
ROIs return `invalidRegion` from both planning and decoding.

Baseline controls use the same consumer/corpus on DMD 2.111.0 and LDC 1.43.0.
Build invocations and versions are retained in `build-*.log` and
`run-receipt.json`; raw API outputs, evaluations and generated files remain
alongside the sources. The initial local harness used the wrong JSON integer
accessor; it was corrected before the retained successful compiler runs.

## Test oracle review

The added raw-byte unit fixtures legitimately distinguish byte preservation
and ROI cropping. Their 24 header/endian/component/depth combinations do not
exercise compressed Predictor 2 or signed SampleFormat.

The GDAL 48-file control is independent for decoded layout/scalars and
correctly reads its ENVI oracle byte order. However, its UInt16 RGB values are
8-bit values multiplied by 257 (`check.py:35–36,56`), so each sample has equal
high/low bytes. Those RGB values cannot detect a sample-byte swap. This is a
scope limitation, not evidence that the observed uncompressed byte order is
wrong: the independent asymmetric native fixtures passed. The GDAL control
also sets `COMPRESS=NONE`, so it cannot qualify P1's path. Some wider retained
research gates exercise experimental decoder implementations; their passes
cannot substitute for this package-root consumer reproducer.

## Version, release and archive boundary checks

- Production modules are byte-identical between fix `ea65f51`, harness
  `f4056b9`, metadata `ee90063` and the requested final candidate. All source
  hashes in `identity.json` match the reviewed candidate; recorded dependency
  source hashes and all three local log checksums match as well.
- The six-compiler receipt prints imageio 0.1.1 and qualifies the earlier
  source state. The qualification README explicitly explains this. The later
  staged receipt prints 0.1.2. It shows actual `dub run --build=debug` archive
  consumer execution under both compiler families, with source assertions;
  the script change really replaced the prior build-only check.
- Metadata is 0.1.2; local release tags stop at v0.1.1 and HEAD has no release
  tag. The final docs/export-ignore commit changes no production modules.
  This review makes no publication, registry, hosted-CI, Pages or deployed
  Dunia claim, and does not approve any such operation.
- The final candidate's actual `git archive` excludes `docs/qualification`
  and retains LICENSE, dub.sdl and source. This review ran the new read
  consumer from that archive with explicitly selected installed dependency
  sources; it did **not** rerun the DUB archive writer gate or establish
  clean registry resolution. Its truthfulness audit of the existing writer
  gate is source/log-based. Raw qualification logs are locally present but
  not tracked in the candidate; the tracked checksum manifest alone does
  not make those receipts available from a Git clone/release archive.

No additional finding was identified in the changed inline integer handling,
uncompressed native-byte transport, or interleaved X-stride correction within
this scope. Findings above preclude a scoped no-findings result.

## Retention and restrictions

All review writes are beneath `/tmp/imageio-012-independent-review-526cdf8`.
No source/CI/git changes, DDox build, merge, tag, release, or full qualification
matrix was performed. Existing two untracked experiment build artifacts were
left alone; repository status is unchanged from the initial observation.

Reproduce the tiny focused compiler runs with `python3 run.py` from this
directory. `python3 probe.py` regenerates fixtures and GDAL numeric oracles;
the compiler-run script reads `requests.json`. `requests-boundary.json` and
`*-boundary.json` retain the separate invalid-ROI check. Installed compiler
and dependency paths are explicit in `run.py` and the build logs.
