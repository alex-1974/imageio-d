# imageio-d — Bounded image I/O for D

The latest published version is [v0.1.2](https://github.com/alex-1974/imageio-d/releases/tag/v0.1.2).
The [published capability matrix](docs/research/CAPABILITY_MATRIX.md) defines
the TIFF, JPEG and PNG contract. The v0.1.2 maintenance release corrected
native TIFF and added raw SubIFD presence and count for inspection.

This README describes `develop`, including the common read/write API,
format capabilities and codec profiles added after v0.1.2. For published
entry points, use the [v0.1.2 README](https://github.com/alex-1974/imageio-d/blob/v0.1.2/README.md).
The [issue status](docs/research/ISSUE_STATUS.md) links release and consumer evidence.

Use the [format admission record and CI gate](docs/research/FORMAT_ADMISSION.md)
when proposing a new format or supported variant.

Research whether an independent Pure-D image I/O library provides a
coherent read/write boundary between encoded image formats/transport and
already-decoded numeric raster/image processing. Investigate existing D
libraries first; implement only when a consumer-driven experiment shows a
capability gap and the repository's admission gate is satisfied.

The package and its public API probes are research-backed. The admitted subset
includes bounded TIFF ROI
decoding and explicit TIFF writers for UInt8/UInt16 strips/tiles, classic and
BigTIFF, Deflate, PackBits, LZW and baseline JPEG-in-TIFF, plus independent
JPEG and PNG read/write paths. On `develop`, uncompressed BMP, packed DIB
and TGA add bounded read/write paths alongside binary Netpbm and QOI.
Colour and CRS interpretation remain outside these paths.

The signature probe and capability query are available from `imageio`:

```d
auto detected = probeImageFormat(source);
if (detected.status == FormatProbeStatus.recognized)
{
    auto reading = formatCapabilities(detected.format, ImageIODirection.read);
    auto writing = formatCapabilities(detected.format, ImageIODirection.write);
    // Inspect the direction-specific profiles before selecting a codec.
}
```

The probe identifies classic TIFF, BigTIFF, JPEG, PNG, BMP, Netpbm and QOI from at most
16 bytes. It also recognizes GIF87a/89a, ICO and ICNS for their sequence
and icon APIs. WebP is identified separately for RIFF inspection.
It distinguishes unknown signatures, truncated prefixes, malformed
fixed-header fields, transport failures and recognized containers with no
codec for the requested direction. A signature identifies the container.
Use the reader or inspector to validate its contents. Packed DIB and TGA
require an explicit format hint on an encoded slice.

| Container | Read access and variants | Write variants |
|---|---|---|
| Classic TIFF | Range reads of chunky UInt8/UInt16 strips and tiles. | Little-endian uncompressed chunky UInt8/UInt16 strips. |
| BigTIFF | Range reads of chunky UInt8/UInt16 strips and tiles. | Little-endian uncompressed strips and uncompressed, Deflate, PackBits, LZW or baseline JPEG tiles. |
| JPEG | Byte slice, baseline 8-bit gray or three components. Component-plane ROI uses an entropy scan or a restart index over the encoded slice. | Baseline 8-bit gray or RGB input to a byte sink, with 4:4:4, 4:2:2 or 4:2:0 sampling. |
| PNG | Byte slice, non-interlaced image decode. Gray at 1/2/4/8/16 bits, palette indices at 1/2/4/8 bits and RGB or alpha layouts at 8/16 bits. | Non-interlaced layouts at the same bit depths, written to a byte sink. |
| BMP / packed DIB | Uncompressed Windows `BITMAPINFOHEADER`, 24-bit BGR or 32-bit BGRX with padded rows, in either vertical direction. | UInt8 RGB to 24-bit BGR or 32-bit BGRX. |
| TGA | Uncompressed 8-bit grayscale, 24-bit BGR and 32-bit BGRX/BGRA in all four origin directions. | UInt8 gray, RGB or straight RGBA. RGB can use 24- or 32-bit storage. |
| Netpbm | One raw PBM (P4), PGM (P5) or PPM (P6) image. Packed 1-bit or native 8-bit/16-bit samples with the original Maxval. | Raw P4/P5/P6. PBM takes packed bits and 16-bit PGM/PPM take big-endian samples. |
| QOI | One QOI 1.0 image with RGB or RGBA UInt8 output. Region reads scan the packet stream and retain the requested samples. | UInt8 RGB or straight RGBA with explicit sRGB or linear signalling. |

Both TIFF readers cover uncompressed blocks, Deflate, PackBits, LZW and the
bounded baseline JPEG paths. JPEG-in-TIFF is limited to UInt8 gray or
three-component 4:4:4 blocks. TIFF inspection reports selected raw GeoTIFF
tags and SubIFD presence. TIFF strip writers can encode selected GeoKeys
and GDAL NoData tags, subject to the writer's bounds. The PNG reader decodes
palette indices, and its writer accepts an explicit palette and text. JPEG
exposes selected component signals and supports explicit EXIF/ICC writes.

`inspectImageMetadata` reports bounded metadata locations and per-field states
for TIFF, BigTIFF, JPEG and PNG. `transferMetadata` lets callers copy selected
known payloads into their own buffer, drop them or reject the transfer.
`ImageRegionInfo.representation` and `inspectPngRepresentation` report numeric
type, packing, byte order and technical palette, CFA and alpha declarations.
See the [representation and metadata contract](docs/research/IMAGE_REGION_CONTRACT.md)
for scan boundaries, storage lifetimes and writer support.

Use `supports` to check a variant. For example, JPEG progressive and PNG
Adam7 return false. Capability descriptors show the applicable default
pixel/input limits and availability of an output byte-budget option.
A zero limit means there is no common default for the reported paths.
The default build supplies read and write paths for every listed container.
The [BMP/DIB and TGA admission record](docs/research/BMP_TGA_ADMISSION.md)
and [Netpbm and QOI admission record](docs/research/NETPBM_QOI_ADMISSION.md)
detail the qualified layouts, metadata and limits.

Existing TIFF callers can keep using `imageio.tiff.detectFormat`, which
reports classic TIFF and BigTIFF as `ImageFormat.tiff`. The neutral probe
reports them separately. `ImageFormat` is re-exported by `imageio.tiff`;
exhaustive switches on it should account for the added enum values.

## Animation API

`inspectAnimation` reports sequence framing and `inspectAnimationFrame`
reports a selected frame's rectangle, timing, disposal, blend and palette.
`readAnimationFrame` decodes one owned, uncomposited APNG or GIF frame by index.
`writeAnimation` and `writeAnimationFile` accept an ascending frame provider
so a caller can reuse its sample buffer. The single-image PNG APIs read
the default image, which APNG may keep outside the animation.

The PNG build profile includes non-interlaced UInt8 RGBA and indexed APNG.
GIF87a/89a decoding returns native UInt8 palette indices and supports
interlaced frames. GIF89a writing uses native indexed rows and supports
global and per-frame palettes. Refer to the
[animation admission record](docs/research/ANIMATION_ADMISSION.md) for
limits, format coverage and external verification.

## Icon API

`inspectIcon` lists the representations of an ICO or ICNS resource in
file order, with an explicit status for each entry.
`readIconRepresentation` decodes one entry by index. For ICO DIBs it
returns native palette indices or RGB(A), with a separate packed AND mask.
For ICNS it exposes the four-character slot type and its pixel scale.

`writeIcon` and `writeIconFile` accept an ordered set of DIB rows or
already-encoded RGBA PNG entries. Use `writeImage` to encode the PNG
pixels first. The [icon admission record](docs/research/ICON_ADMISSION.md)
lists the supported slots and bit depths, limits, and deferred entries.

## WebP research

`inspectWebp` checks bounded RIFF framing and reports the canvas, bitstream
kind, alpha declaration, embedded metadata ranges and framed animation count.
The WebP signature reports `FormatProbeStatus.unavailable` for pixel I/O.
The [WebP research record](docs/research/WEBP_RESEARCH.md) describes the
separate experimental VP8L reader and writer, their interoperability evidence
and the deferred capabilities.

## Compile-time codec selection

The default DUB configuration `library` includes all codec families.
Library consumers can select a smaller profile in their own DUB manifest:

```sdl
dependency "imageio-d" path="../imageio-d"
subConfiguration "imageio-d" "png-only"
```

The selection profiles are `tiff-only`, `png-only`, `jpeg-only`,
`tiff-png`, `tiff-jpeg`, `png-jpeg`, `bmp-only`, `tga-only`, `bmp-tga`,
`netpbm-only`, `qoi-only`, `netpbm-qoi`, `gif-only`, `png-icons` and
`ico-dib-only`. Signature probing still identifies
disabled formats and reports `FormatProbeStatus.unavailable`. The neutral
read and write facade reports `unsupportedFormat` for a disabled codec.
JPEG compression inside TIFF requires both the TIFF and JPEG families.

See the [codec selection contract and measurements](docs/codec-selection.md)
for compatibility, capability and linked-code details.

## Common read and write API

`inspectImage`, `readImage` and `readImageRegion` identify the format from
the source bytes or accept a format hint on a byte slice. Reads return owned
native sample storage. The same `writeImage` and `writeImageFile` entry
points take an explicit `ImageEncodeRequest` for each listed container.

```d
import imageio;

// This example reads a little-endian, single-band UInt16 TIFF.
auto window = readImageRegion("source.tif", ImageWindow(12, 8, 64, 32));
assert(window.complete);
assert(window.region.info.sampleFormat == SampleFormat.u16);
assert(window.region.info.componentCount == 1);
assert(window.region.info.representation.samples.byteOrder == ByteOrder.littleEndian);

auto request = ImageEncodeRequest(ImageFormat.tiff, 64, 32, 1, 16, ByteOrder.littleEndian);
auto written = writeImageFile("crop.tif", request, window.region.data,
    window.region.info.rowStrideBytes);
assert(written.complete);
```

| Input | TIFF / BigTIFF | PNG / JPEG / BMP / Netpbm / QOI | Packed DIB / TGA |
|---|---|---|---|
| Encoded byte slice | Range reads within the slice | Decode from the slice | Pass the format hint and the slice |
| File path | Range reads | Pass an encoded scratch buffer | Read into a bounded slice and pass the format hint |
| transport-d `ByteSource` | Range-capable source | Wrap it in a `SourceReader` and supply encoded scratch | Stage a bounded slice and pass the format hint |
| transport-d `ByteReader` | Requires a range-capable source | Read through EOF into supplied encoded scratch | Stage a bounded slice and pass the format hint |

For PNG, JPEG, BMP, Netpbm and QOI, the caller chooses how much encoded input to stage. A
sequential read may consume one extra byte to tell an exactly full buffer
from an oversized stream. TIFF opens the first IFD through the common API.
The format-specific level and overview entry points remain available.

A TIFF window reports the intersecting blocks, bytes decoded and actual
range bytes read. PNG and JPEG decode the full image and report that cost
before cropping. PNG preserves its original packing and UInt16 byte order.
JPEG returns the native component planes, including their subsampling and
crop phase. The JPEG writer accepts gray or explicitly declared RGB rows.
Applications can choose how to convert multicomponent JPEG planes for writing.
BMP, DIB and TGA windows copy only the requested samples into top-left-relative
gray, RGB or RGBA rows and report `ImageReadPath.rasterRows`. Inspection
exposes the encoded offset, pitch, pixel width and origin in
`ImageInspection.rasterStorage`. Netpbm also reads windows directly from
rows and exposes the variant and Maxval in `ImageInspection.netpbm`.
QOI scans the complete packet stream, reports `ImageReadPath.qoiScan`,
and preserves the declared colour space and returned channel values.

`ImageReadLimits` sets encoded-input, scratch, output and pixel budgets.
For TIFF, the encoded budget applies to cumulative range requests. The
scratch budget counts variable codec allocations and the intermediate full
image used for a PNG/JPEG crop. Failed reads return no partial region.
`ImageEncodeOptions` carries the TIFF rows-per-strip, PNG colour type and
palette/text, JPEG quality/sampling/restart controls, BMP/DIB and TGA storage
options, Netpbm Maxval, QOI colour space and writer budgets.
Set `hasUnmappedMetadata` when the selected writer would omit source metadata.
The default policy rejects that loss. An explicit allowance reports partial
preservation or discard. Sink writes report partial byte counts. File writes
stage beside the destination and publish after encode and close succeed.

The existing `ImageWriteRequest` overloads continue to write classic TIFF.
The TIFF-specific level, tiled and compressed writer APIs remain available
alongside the new common overloads.

## Qualifying release changes

Each new read or write profile needs declared variants, native sample and
metadata rules, malformed-input and partial-I/O checks, ownership and limits,
DMD/LDC and independent reference evidence, and a relevant consumer workflow.
Use the [variant qualification](docs/research/RELEASED_VARIANT_QUALIFICATION.md)
for the open PNG, JPEG and TIFF slices.

Format detection uses the content signature. File extensions and HTTP content
types are hints only. The decoder returns technical `ImageRegion` data; it
does not assign RGB(A), NoData, radiometric or CRS semantics.

## Dependency boundary

The imageio package depends on transport and compression, but not on
`raster-d` or `imagery-d`:

```text
containers-d → transport-d → imageio-d
                              ↓
                         ImageRegion
                              ↓
                  imagery/raster adapters
```

`imagery-d` may materialize an `ImageRegion` into a `raster-d` lease. That is
an imagery-side integration choice and is not part of imageio's core
dependency graph.

## Motivation

`imagery-d` must operate on image semantics independently of the original
file format, codec, or origin. `raster-d` owns generic retained raster memory,
views, strides, ROI and numerical raster processing. `color-d` owns colour
mathematics. None should silently become a JPEG, PNG, TIFF, EXR or HTTP
implementation. This repository evaluates the missing format/interchange
boundary without duplicating those libraries.

## Candidate domain (not accepted API)

- Encoded resource discovery / format identification and safe decoder selection.
- Source access through local files, caller-supplied bytes/streams and
  eventually ranged remote transport when justified.
- Explicit header and representation metadata discovery; no hidden assumption
  that four bands means RGBA or ushort means normalized sRGB.
- Decode native region/window when the backend permits it; surface when
  full decode is unavoidable rather than promising arbitrary cheap ROI.
- Explicit destination/storage integration with public `raster-d` ownership
  and leases; compare direct adoption, caller-owned buffers and copying.
- Encode/write is a first-class product requirement. Each format and direction
  needs a separately qualified subset, explicit representation, failure,
  partial-write and metadata-loss policies.
- Preserve source metadata and provenance faithfully; any mapping into
  image-channel, NoData, alpha, spectral or presentation semantics is explicit
  and governed by the accepted `imagery-d` M1/M2 contracts.
- Investigate metadata and color-profile handling but do not implement a
  second colour-management engine.

## Explicit non-goals

- No new pixel/raster storage class, ROI engine, generic kernel or raster cache.
- No image processing, display mapping or implicit colour conversions.
- No competing TIFF/JPEG/PNG codec implementations without evidence.
- No general source scheduler/cache/DAG merely to support one reader.
- No compulsory `imagery-d` dependency. Generated rasters and image-processing
  consumers without files must remain independent of image I/O.

## Candidate relationships

```text
application/adapter ----> imageio-d (candidate)
         |                    |
         v                    v
     imagery-d ----------> raster-d
         |
         v
      color-d
```

`imageio-d` and `imagery-d` remain decoupled at the implementation level.
`imageio-d` returns the neutral `ImageRegion` contract; `imagery-d` may depend
on imageio-d for convenient ingestion and may materialize that region into
`raster-d`. `imageio-d` itself does not depend on either imagery-d or raster-d.

GDAL is test-only. It is used by the reproducible fixture/oracle scripts and
the optional public integration CI job to create and validate GeoTIFF and
overview fixtures. It is not an imageio-d dependency, runtime backend or
public API requirement.

## Sources / current prior evidence

- D Gamut: https://codemirror.dlang.org/packages/gamut
- D imageformats: https://codemirror.dlang.org/packages/imageformats
- OpenImageIO: https://openimageio.readthedocs.io/
- libvips: https://www.libvips.org/
- GDAL raster data model: https://gdal.org/en/stable/user/raster_data_model.html
- GeoTIFF: https://www.ogc.org/standards/geotiff/
- imagery-d M1: https://github.com/alex-1974/imagery-d/blob/develop/docs/adr/0002-image-semantic-core.md
- imagery-d M2: https://github.com/alex-1974/imagery-d/blob/develop/docs/adr/0003-source-cache-pipeline-architecture.md
- raster-d: https://github.com/alex-1974/raster-d

## Development and activation policy

The repository contains the released `dub.sdl`, `source/` tree and
package-root module for reproducible consumers. The supported public subset
and unsupported variants are frozen by the release documentation. Follow
`AGENTS.md`, `ROADMAP.md` and current workspace engineering rules.

## Product hypothesis

The project investigates a **D-native** image-I/O library from the beginning.
Existing D and native libraries are research references and correctness/
performance comparators, not runtime backends or wrappers for the eventual
library. A production package is justified only if its API and contracts make
technical image interchange substantially more natural for D consumers than
direct use of an existing library.

The intended differentiator is a D-idiomatic, format-neutral boundary between
encoded sources and `raster-d`/`imagery-d` consumers:

- native sample and technical-metadata fidelity;
- explicit source inspection, region reads, layouts and conversions;
- visible ownership, borrowing, lifetimes and bounded residency;
- no implicit RGBA, colour, radiometric or NoData interpretation;
- direct composition with `raster-d` storage, views and leases;
- Pure-D builds with DMD and LDC, subject to measured correctness and
  performance evidence.

The API must feel like a natural D library. Names, modules, structs, slices,
`scope`, `ref`, `@safe`, `@nogc`, error handling and ownership vocabulary are
first-class research subjects, not post-hoc polish. See the accepted research
direction in `docs/adr/0001-pure-d-native-direction.md` and the API questions
in `docs/adr/0002-d-idiomatic-api-contract.md`.

## Intended consumers and scope

General image-editing software, scientific image editing, and `dunia`
satellite-image analysis are intended consumers. The
[GeoTIFF/COG handoff gate](docs/research/CONSUMER_VALIDATION.md) uses released
imagery-d and raster-d, including the Sentinel-2 B02 COG from the Dunia
requirement. Its georeferenced export is assembled by a consumer adapter
with GDAL. Dunia's native application integration remains tracked separately.
JPEG and PNG read/write and TIFF write also have separate DMD/LDC,
malformed-input, partial-I/O and independent consumer-shaped gates.

`imageio-d` owns encoded formats and technical representation. `raster-d`
owns storage/views/ROI; `color-d` owns colour mathematics; `imagery-d` owns
image meaning and processing. Applications or thin adapters select source,
semantic binding and export policy. Generated imagery must not require I/O.
See `docs/adr/0006-image-io-for-imagery.md` and
`docs/research/CONSUMER_READ_WRITE.md`.
Current profiles, historical evidence and explicit gaps are in the
[capability matrix](docs/research/CAPABILITY_MATRIX.md). The first PNG read/write experiment is
under `experiments/png_rw/`. It now includes row-bounded IDAT decoding,
technical indexed/packed reads and an explicit fast stored-row write option;
the adaptive-filter, provider-backed fast-Deflate and conservative metadata-transfer
probes add evidence, but speed/size qualification and semantic metadata
trade-offs are not resolved. A separate
uncompressed classic-TIFF writer oracle is under `experiments/tiff_write/`,
and `experiments/jpeg_gate/` now includes a bounded Pure-D baseline JPEG
read/write experiment with independent DMD/LDC oracles and explicit variant
limits.
For JPEG specifically, the RGB8 transforms in the internal oracle are not a
proposed production colour API: native components and explicit `color-d`/
application conversion are the research direction in
`docs/research/JPEG_COLOR_BOUNDARY.md`. The native-plane, explicit signalling,
bounded I/O-failure and independent malformed-seed probes are documented in
`docs/research/JPEG_GATE_PLAN.md`. Source/sink and partial-write admission
questions remain open in `docs/research/JPEG_SOURCE_SINK_CONTRACT.md`.
An additional research-only native-plane read–modify–write surrogate now
preflights EXIF/ICC and unknown APP/COM markers, then checks explicit metadata
copy or discard; it is not a real editor or `imagery-d` consumer test.

The [December 2026 compiler rollout](docs/compiler-matrix-adoption.md) records
the comparison on the v0.1.1 baseline while v0.1.2 was held. The later
[v0.1.2 release qualification](docs/research/ISSUE_STATUS.md#publication-and-consumer-evidence)
links the native TIFF and SubIFD receipts and publication checks.
