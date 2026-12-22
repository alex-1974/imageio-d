# Roadmap — research and admission gates

The bounded TIFF, PNG and JPEG package is published through [v0.1.2](https://github.com/alex-1974/imageio-d/releases/tag/v0.1.2).
The maintenance release covers native TIFF corrections and technical SubIFD
inspection. The [capability matrix](docs/research/CAPABILITY_MATRIX.md) records
the separate `develop` writer, I/O and format work. The
[issue reconciliation](docs/research/ISSUE_STATUS.md) links the release,
consumer evidence and remaining verification by issue.

M0–M6 below preserve the admission plan started in October 2026. The bounded
release has shipped. Broader formats and deployed Dunia validation have
separate qualification gates.

## M0 — Scope and product hypothesis

- Pure-D implementation is the intended direction from the first production
  slice; no C/C++ backend or wrapper is part of the target architecture.
- Existing libraries remain comparison references, not dependencies.
- The first experiment must be narrow: one format family and a
  consumer-shaped vertical slice are preferable to a speculative codec suite.
- API ergonomics, naming, module structure and ownership vocabulary are
  admission criteria alongside codec correctness.

Exit evidence: accepted ADRs 0001/0002, a pinned comparison matrix, concrete
consumer flows and a research plan with independent correctness oracles.

## M1 — Responsibility / dependency boundary

- Confirm what belongs to image I/O, `raster-d`, `imagery-d`, `color-d`,
  Pure-D format modules, and application source selection.
- Map `imagery-d` ADR 0003 Source/Resource/Locator/AccessBackend/Decoder and
  L1/L2/L3 cache boundaries; do not implicitly overturn that accepted model.
- Decide which existing libraries are reference-only and which Pure-D format
  capability is independently reusable.
- Record `adopt`, `reference only`, `defer`, or `reject` for each candidate.

## M2 — Audit existing implementations

Compare Gamut, imageformats, OpenImageIO, GDAL and libvips. Capture exact
versions, licences, runtime dependencies, supported sample/channel formats,
stream access, metadata fidelity, error handling, and decoder safety.

## M3 — API and consumer experiments

Draft competing APIs for file, memory and stream input; inspection; native
window reads; caller-owned output; owned results; encoding to a file or
caller-owned sink; explicit representation/options and metadata-loss policy;
metadata transfer; and structured read/write errors. Evaluate them against
real D snippets and the `raster-d` and `imagery-d` vocabulary. Do not
implement production types yet.

## M4 — Codec, ownership and performance experiments

The initial format experiment was the bounded Pure-D TIFF core (ADR 0003).
JPEG/PNG read and write, TIFF write and other consumer-justified formats need
their own gates; GeoTIFF, BigTIFF, compression and COG remain separate gates.

Proof cases (minimum):
- PNG RGB/RGBA including alpha metadata;
- TIFF/GeoTIFF native 16-bit multiple-band sample preservation;
- a large windowed/tiled dataset (GeoTIFF/COG) versus forced full decode;
- non-file in-memory/generated source bypass;
- negative tests: truncation, malformed metadata, unsupported type/codec;
- borrowed/retained lifetime after decoder and cache disposal;
- memory peaks, buffer copies, exact ROI equivalence and byte amplification.

No promise that every format module supports every variant or both directions
before its own gate passes. External libraries are oracles, not runtime backends.

The three prospective read/write flows (general image editor, scientific image
editor and `dunia` satellite analysis) are defined in
`docs/research/CONSUMER_READ_WRITE.md`. The
[GeoTIFF/COG handoff gate](docs/research/CONSUMER_VALIDATION.md) exercises the
released imagery-d and raster-d consumer APIs and an application-owned
export. It qualifies the tested satellite handoff. The deployed Dunia
workflow and editor-specific coverage have separate qualification work.

## M5 — Explicit admission decision

Demand one real read/write consumer path, independent correctness
oracle/reference, reproducible corpus, memory/ownership/failure contracts,
DMD/LDC matrix,
optimized LDC benchmarks, and documented trade-offs. If direct dependencies
or narrow adapters are sufficient, reject the standalone production package.
The [bounded package decision](docs/research/ADMISSION_DECISION.md) and later
release records apply to the declared 0.1.x scope. Separate admission evidence
is still required for new variants and actual editor or Dunia deployment.

## M6 — Conditional implementation

Only if M5 accepts a coherent standalone domain: define DUB package, public
Ddoc/API, module naming and minimal Pure-D format modules, positive/negative
compile contracts, CI/release gates, licence and consumer smoke. Avoid
speculative scheduler, cache, backend-wrapper or universal-plugin features.

Original admission checklist: `docs/research/ADMISSION_CHECKLIST.md`.
Provisional next format-gate research priorities, conditional on actual
consumer evidence, are in `docs/research/NEXT_FORMAT_GATE_PRIORITY.md`.

The original uncompressed TIFF decision preceded the additional compression,
BigTIFF, GeoTIFF/COG, PNG and JPEG gates in `docs/research/FORMAT_GATES.md`.
The published subset reflects their subsequent qualification.

## M7 — Released-format consolidation

The [M7 tracker](https://github.com/alex-1974/imageio-d/issues/47) links the
v0.1.2 qualification, the writer isolation changes on `develop` and the
[separately qualified format variants](docs/research/RELEASED_VARIANT_QUALIFICATION.md).
The [remaining validation](docs/research/ISSUE_STATUS.md#outstanding-validation)
tracks sustained malformed-input testing, an independent-host benchmark
and actual application acceptance.
