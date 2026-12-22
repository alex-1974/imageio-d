# Format admission

Use one admission record for each format, supported subset and direction.
Write separate records when reading and writing have different limits,
metadata rules or consumer evidence. The [format-specific gates](FORMAT_GATES.md)
add requirements for their respective formats.

## Admission record template

Copy this table into the implementation issue or qualification record. Fill in
the evidence and the decision for each row. Use a reasoned deferral for an
unqualified variant, operation or direction.

| Requirement | Evidence to record |
|---|---|
| Consumer and scope | Link the consumer requirement, lawfully usable inputs and a concrete read-to-processing or export-and-reopen workflow. Name the smallest useful subset and its baseline commit. |
| Specification and rights | Pin the specification revision, relevant sections and reference tool versions. Record implementation licences, fixture redistribution terms and any codec licensing or patent review needed for admission. |
| Format capabilities | Enumerate read or write variants by version, layout, sample width/type, channel order, alpha, compression, tiling, frame or overview semantics and byte order. List nearby unsupported variants, their typed errors and the matching capability tests. |
| Sample and metadata contract | Show exact lossless samples or a justified lossy metric and error bound. Record raw technical metadata, explicit transfer and declared loss, including rejection under the loss policy. Keep colour, CRS and other semantic interpretation outside image I/O. |
| Access and ownership | List the supported slice, ranged, sequential, file or sink paths, window cost and fallback. Test permitted aliasing, scratch lifetimes, retained results, short I/O and staging or partial-output behavior. |
| Bounds and failures | Record effective input, output, pixels, scratch, page/frame and expansion limits as applicable. Test truncation, invalid ranges, numeric overflow, unsupported variants and limit boundaries. Capture errors, accepted sink bytes, and whether returned storage or a destination was changed. |
| Independent verification | Pin independently produced read fixtures and an independent writer reopen check. Publish comparison commands, exact samples or tolerances, a reproducible corpus and its SHA-256 manifest. Add deterministic regressions for discovered failures. |
| Compiler and package evidence | Link DMD and LDC receipts, dependency versions, build flags and package-archive consumer results. Record which codec selections were qualified and any compiler or platform limitation. |
| Robustness over time | Define generated cases, seeds, bounded process and codec budgets, and pass/fail invariants. Run a small suite in PR CI and an extended suite on a schedule. Retain the command and seed for a failure so it can be reproduced locally. |
| Performance | Define representative inputs and operations, release optimization flags, warm-up, repeats and comparison semantics. Retain latency, throughput, peak RSS, buffer copies where material, and read/decode amplification for windows. Record the observed trade-off against the chosen baseline. |
| Ownership and dependencies | Decide separately for each reusable primitive. ImageIO owns container interpretation and format orchestration, transport-d owns byte access, and reusable compression belongs with its qualified native owner. Link any dependency request to a demonstrated gap and an actual consumer. |
| Decision | Record the exact admitted public subset, or a deferral or rejection with its reason. Link the approved evidence, limitations and any documentation or capability change. |

Use independent libraries at the evidence boundary. The runtime direction
remains [Pure D](../adr/0001-pure-d-native-direction.md) with the neutral
`ImageRegion` and the established transport and compression dependencies.
[FlashRaw #2](https://github.com/alex-1974/imageio-d/issues/2) is tracked as a
source of research ideas. Reconsider an idea when an equivalent workload and
its native owner are established.

The [BMP/DIB and TGA record](BMP_TGA_ADMISSION.md) and the
[Netpbm and QOI record](NETPBM_QOI_ADMISSION.md) apply this template
to row-oriented and sequential packet formats. The
[animation record](ANIMATION_ADMISSION.md) qualifies raw frame I/O.
The [icon record](ICON_ADMISSION.md) qualifies alternate representations by index.
The [WebP research record](WEBP_RESEARCH.md) qualifies RIFF inspection and
records separate VP8L read and write experiments.
The [HEIF, AVIF and JPEG XL record](MODERN_STILLS_RESEARCH.md) applies the
container and independent oracle gates to modern still-image research.
The [camera RAW record](CAMERA_RAW_RESEARCH.md) qualifies native DNG and
selected NEF mosaics and a narrow DNG re-export in research.
The [HDR, scientific and texture inventory](FORMAT_EXTENSION_INVENTORY.md)
records separate core read/write decisions and executable reference checks.
The [released PNG, JPEG and TIFF record](RELEASED_VARIANT_QUALIFICATION.md)
tracks read and write gaps, published fallback behavior, independent baseline
measurements, and the real Sentinel-2 consumer handoff.

## Reusable CI job

The [Format admission workflow](../../.github/workflows/format-admission.yml)
executes the reference TIFF suite on DMD and LDC. It runs on codec changes in
PRs, on `develop` pushes, and weekly with 4,096 generated cases per compiler.
The short profile uses 128 generated cases and a stable seed. Scheduled runs
use their run number as the seed. Repeat the recorded seed locally with
`--seed`. Each run also checks every strict prefix of the seed image.
A missing suite, failed assertion, crashed process,
missing evidence or timeout fails its job. A successful job supplies evidence
for review of the admission record.

To register another suite, add `tests/format-admission/<suite>/` with these files
and call the workflow with that suite name.

- `corpus.py` implements `generate <directory>` and
  `verify <directory> <encoded-output>`. Check the generated bytes against a
  committed manifest. Pin any external oracle invoked by the verifier.
- `dub.sdl` builds an executable called `imageio-admission-consumer` using a path
  dependency on `../imageio-d` and an `admission` build type. The runner extracts
  the Git archive and copies the locked dependency selections before building.
- The executable implements `check <corpus> <generated-cases> <seed> <output>`
  and `measure <corpus> <workload>`. Write the artifact for independent
  verification to `<output>`, such as a writer's encoded file or a
  reader's native samples. Treat correctness failures as nonzero exits.
  Keep generated inputs within the documented budgets.
- `suite.json` lists the named `benchmarks` for the LDC cell. Describe what
  constitutes equivalent work, especially for sequential fallback or metadata.

Example caller job for the reference suite.

```yaml
jobs:
  tiff-admission:
    uses: ./.github/workflows/format-admission.yml
    with:
      suite: tiff
      extended: false
```

Local run on Linux with DUB 1.40.0, GNU time and the indicated compiler
executables.

```sh
python3 tools/check-format-admission.py --suite tiff --compiler dmd \
    --cell dmd-2.111.0 --output evidence/format-admission/tiff-dmd
python3 tools/check-format-admission.py --suite tiff --compiler ldc2 \
    --cell ldc-1.41.0 --output evidence/format-admission/tiff-ldc --extended
```

## Reference TIFF evidence

The synthetic reference covers little-endian, uncompressed Classic TIFF with
8-bit grayscale strips and a shorter final strip. The Python generator
constructs the read fixtures independently of ImageIO. The independent Python
writer check reopens the emitted directory and compares strip payloads byte
for byte. Reuse the public TIFF writer consumer for the separate GDAL oracle,
and record real application evidence in the format's admission record.

The checked-in [corpus manifest](../../tests/format-admission/tiff/corpus.sha256)
pins the small read/write fixture, the benchmark input and the malformed,
truncated, oversized and unsupported planar-layout cases. The suite records
typed failures, ownership after modifying the input, bounded output and
partial-sink bytes. Its generated-input loop logs the fixed seed, number of
strict prefixes, generated cases, successful decodes and rejections. An
accepted generated image must stay within its output and I/O budgets. A
rejected image must publish empty pixel storage.

The workflow uploads a separate artifact per compiler with `receipt.json`,
version and build logs, the hashed corpus, independent validation logs, and
the encoded fixture. Download the matching artifact for the commit being
reviewed. A failed stage retains its command, log and failure status.

The optimized LDC build keeps assertions and bounds checks enabled. It
measures whole-image read, a non-origin window across four strips, and writing
the same 1025×769 grayscale image. Each workload warms up once, then times 24
operations over memory. Compilation, corpus creation, warm-up and oracle
comparisons are outside the measured interval. Three separate processes per
workload report elapsed nanoseconds and peak RSS in KiB. RSS is the process
high-water mark including setup and fixture buffers. Derive median throughput
from the three timings and the input or output bytes for that workload.
Read amplification divides encoded bytes actually requested, including
metadata, by returned sample bytes. Decode amplification uses decompressed
block bytes in the numerator. The write measurement reports native input
and encoded output bytes. CI records timings for review alongside the
hardware and toolchain without applying a fixed wall-clock threshold.
