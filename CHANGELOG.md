# Changelog

This file records release changes and post-release validation commitments.

## Unreleased

- identify WebP signatures and expose bounded RIFF inspection. Experimental
  VP8L read/write evidence is collected separately from package pixel I/O.

- add explicit ICO and ICNS representation inspection, reading and writing,
  with indexed and 32-bit ICO DIBs, separate AND masks, and PNG entries;

- add GIF87a/89a native frame reading and GIF89a writing through the animation
  API, with per-frame palettes, interlaced reading and bounded GIF LZW;

- add animation inspection, raw frame-by-index reading and provider-based
  writing for non-interlaced UInt8 RGBA and indexed APNG, with GIF sequence
  structure inspection;

- add binary Netpbm PBM, PGM and PPM and RGB/RGBA QOI through common read,
  region and write APIs, with native sample values and codec-selection profiles;

- add uncompressed Windows BMP and packed DIB (24-bit BGR and 32-bit BGRX)
  and TGA (8-bit gray, 24-bit BGR and 32-bit BGRX/BGRA) through the common
  I/O API, with direct window reads and dedicated codec-selection profiles;

- write the offset and byte count inline for single-tile BigTIFF images
  using uncompressed, Deflate, LZW, PackBits or JPEG tiles;
- add DUB codec selection for TIFF, PNG and JPEG, with the full package as
  the default and explicit capability reporting for disabled codecs;

- add common inspection, owned reads and region reads, including explicit
  sequential staging, budgets and observable ROI costs;
- dispatch common sink and atomic file writes to TIFF, BigTIFF, PNG and JPEG
  with native input controls and metadata dispositions;
- decode intersecting TIFF strips once per window and enforce the PNG
  output-byte budget including chunk framing and metadata;

- describe native sample packing, byte order, alpha and storage provenance;
- add bounded metadata catalogs and explicit payload copy, drop and reject;
- preserve inline and out-of-line TIFF technical metadata at the correct
  classic TIFF or BigTIFF value-field width;

- add bounded signature probing and direction-specific capability discovery
  for classic TIFF, BigTIFF, JPEG and PNG;

- isolate concurrent file writers with exclusive staging files and report
  write, close and rename failures before publishing output;
- require transport-d v0.2.3 for Windows file I/O.

## 0.1.2

- Preserve raw SubIFDs tag presence and first count during TIFF inspection,
  allowing strict consumers to reject embedded overview containers without
  traversing them. No child-directory decoding support is added.

- Resolve uniform component BitsPerSample arrays during TIFF inspection, before
  layout/decode planning. Correct inline integer arrays for classic/BigTIFF and
  both byte orders. Preserve mixed-depth rejection and bounded metadata reads.
- Report complete interleaved pixel strides for multi-component TIFF regions;
  keep per-component channel offsets distinct from the logical X-sample step.
- Reconstruct UInt16 Predictor 2 at component width in file byte order, including
  carry/wrap, and accept compressed strip sizes smaller than the decoded size.
- Reject explicit signed, floating, undefined or mixed TIFF SampleFormat before
  returning unsigned output; the admitted decoder subset remains UInt8/UInt16.
- Add controlled six-version DMD/LDC qualification with DUB 1.40.0 and actual
  multi-component TIFF samples checked against GDAL. Execute the clean archive
  consumer under both compiler families, with assertions enabled.

## 0.1.1 — bounded public release

- added the format-neutral bounded TIFF writer entry points `writeImage` and
  `writeImageFile`;
- added same-directory atomic file publication and explicit writer request,
  sink, limit and failure contracts;
- exposed TIFF decode cost/path reporting for bounded COG-style reads;
- documented public Sentinel-2/COG window decoding, overview selection and
  the remaining remote-consumer boundaries;
- refreshed generated DDox coverage for the new writer and decoder contracts.

## 0.1.0 — release candidate

- qualified TIFF read/write scope for classic TIFF and BigTIFF UInt8/UInt16
  chunky strips/tiles, uncompressed, Deflate, PackBits, LZW and baseline
  JPEG-in-TIFF paths;
- qualified non-interlaced PNG and baseline JPEG read/write paths with explicit
  representation, metadata-loss and resource-limit policies;
- added caller-owned source/destination, explicit sinks, partial-write
  results, malformed-input handling and DMD/LDC consumer gates;
- added clean package-archive, licence, dependency and rendered DDox checks;
- documented unsupported variants and post-release real-consumer,
  second-host, fuzzing and broader performance validation.

## Historical research baseline

- merged the neutral `ImageRegion`/`ImagePlane` geometry and metadata probes;
- qualified DMD/LDC TIFF, GeoTIFF consumer and research-gate CI runs;
- aligned the transport integration with `transport-d` v0.2.1 and its
  structured `ReadResult` failure contract;
- clarified package metadata and Ddoc module boundaries;
- retained explicit unsupported-variant and technical-metadata boundaries;
  no claim of a complete TIFF/JPEG/PNG implementation is made.

The declared 0.1.0 subset, ownership/lifetime contract, generated Ddoc site,
dependency revisions, compatibility policy and consumer smoke tests are frozen
together. Real application integration is tracked after publication.
