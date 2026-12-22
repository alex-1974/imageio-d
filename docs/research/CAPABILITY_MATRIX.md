# Image I/O capability matrix

The published contract is [v0.1.2][release], a bounded Pure-D TIFF, JPEG and
PNG package. Read and write profiles are independent. `develop` observations
below are bound to [`b2d1f3d`][develop]. See the [issue reconciliation](ISSUE_STATUS.md)
for exact release, compiler and consumer evidence.

## Published v0.1.2

| Format | Read | Write | Explicit limits |
|---|---|---|---|
| Classic TIFF | Chunky UInt8 and UInt16 strips and tiles with native window access. Declared uncompressed, Deflate, PackBits, LZW and bounded JPEG-in-TIFF paths. | Little-endian uncompressed chunky UInt8 and UInt16 strips through the TIFF-specific APIs or `ImageWriteRequest`, `writeImage` and `writeImageFile`. Selected GeoKeys and NoData may be supplied. | Signed, float, mixed-width and planar storage fall outside this public slice. JPEG-in-TIFF uses UInt8 gray or three-component 4:4:4 blocks. |
| BigTIFF | Corresponding bounded chunky strip and tile paths with 64-bit addressing and exact native samples. | Format-specific little-endian uncompressed strip writing and uncompressed, Deflate, PackBits, LZW or baseline JPEG tiled writing. | The single-tile offset/count regressions were fixed on `develop` in `7f39219` and `4af4f2d`. The later JPEG staging correction is `b2d1f3d`. |
| GeoTIFF and COG | Selected raw affine tags, GeoKey directory and NoData; native tiled UInt16 Deflate Predictor 2 windows and explicitly selected linked IFD overviews through a range-capable source. v0.1.2 exposes technical SubIFD presence and count. | TIFF can serialize selected GeoKeys and NoData. The verified georeferenced crop export passes native TIFF samples and technical tags to an application adapter, which writes the GeoTIFF with GDAL. | SubIFD traversal, native affine serialization, COG layout writing and general metadata preservation are separate gates. CRS objects, resampling, interpretation and HTTP policy remain with consumers or transport. |
| JPEG | Baseline 8-bit gray and supported three-component JPEG, with native planes and baseline 4:4:4, 4:2:2 and 4:2:0 geometry. Slice-based full and bounded ROI paths. Selected metadata inspection and explicit crop phase/state. | Baseline 8-bit gray or RGB rows to a byte sink, with explicit quality and sampling and opt-in EXIF/ICC write handling. | Progressive, CMYK, and a complete colour/siting or metadata-loss contract for every source remain open. Callers select conversion and materialization policy. |
| PNG | Non-interlaced native gray, indexed, gray+alpha, RGB and RGBA. Packed gray/indices at the declared 1/2/4-bit depths, and byte-aligned 8/16-bit depths for the applicable layouts. | Non-interlaced output with explicit palette and text options for the supported layouts. | Adam7 and APNG pixel/sequence output do not belong to this release. Arbitrary ancillary copy and colour interpretation remain separate. |

## Evidence on develop

| Area | Qualified scope on `develop` | Evidence |
|---|---|---|
| Unified I/O | Signature probing, direction-specific capabilities, metadata inventory/transfer, shared inspect/read/window/write entry points and selected compile-time codec profiles. Legacy TIFF/JPEG/PNG entry points remain available. | [README](../../README.md), [`fe3866a`][55], [`f565541`][56], [`eae8d4b`][58], [`d47c590`][59] |
| TIFF, JPEG, PNG | Single- and multi-strip, cross-strip and cross-tile regressions, single-tile directory fixes and bounded JPEG writer staging. Open variants have an independent admission record. | [Released-variant qualification](RELEASED_VARIANT_QUALIFICATION.md) |
| BMP/DIB, TGA, Netpbm and QOI | Bounded read/write for declared uncompressed BMP/DIB and TGA, binary P4/P5/P6 and QOI profiles. | [BMP/DIB and TGA](BMP_TGA_ADMISSION.md), [Netpbm and QOI](NETPBM_QOI_ADMISSION.md) |
| APNG, GIF, ICO and ICNS | Declared raw frame or representation reads and writes through dedicated APIs. | [Animation](ANIMATION_ADMISSION.md), [Icons](ICON_ADMISSION.md) |
| WebP; HEIF, AVIF and JPEG XL; camera RAW | Specific container inspection, generated-corpus experiments and native sample or framing probes. Individual profiles and limits are recorded in each gate. | [WebP](WEBP_RESEARCH.md), [Modern still images](MODERN_STILLS_RESEARCH.md), [Camera RAW](CAMERA_RAW_RESEARCH.md) |
| HDR, scientific and texture formats | Direction-specific inventory and executable reference checks. | [Extension inventory](FORMAT_EXTENSION_INVENTORY.md) |

The 2026-11-08 matrix described local research probes at the time of initial
admission. Those results remain in the [v0.1.2 evidence snapshot][historical]
and the linked gate documents. The current [consumer record](CONSUMER_VALIDATION.md)
separates the real Sentinel-2 imagery/raster handoff from the editor and Dunia
application workflows still awaiting validation.

New format or variant decisions use the [format admission checklist][admission].
Pure-D imageio owns container and codec mechanics. Transport, reusable
compression, raster storage, colour mathematics and image semantics remain in
their respective packages. GDAL, Pillow and ImageMagick provide independent
fixtures and oracles.

[release]: https://github.com/alex-1974/imageio-d/releases/tag/v0.1.2
[develop]: https://github.com/alex-1974/imageio-d/commit/b2d1f3d63326d603f0601ece7dda4c9923b4e9e3
[historical]: https://github.com/alex-1974/imageio-d/blob/v0.1.2/docs/research/CAPABILITY_MATRIX.md
[55]: https://github.com/alex-1974/imageio-d/pull/55
[56]: https://github.com/alex-1974/imageio-d/pull/56
[58]: https://github.com/alex-1974/imageio-d/pull/58
[59]: https://github.com/alex-1974/imageio-d/pull/59
[admission]: FORMAT_ADMISSION.md
