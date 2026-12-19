# ImageRegion contract

`ImageRegion` is a technical decoded-image handoff. It is independent of
`raster-d` and `imagery-d`.

## Ownership

`decodeRegion` and the JPEG plane decoders return GC-managed arrays whose
storage is independent of the encoded source. They report
`PixelStorage.owned`. Copying a region or retaining a live slice keeps the
same backing data accessible. The arrays can alias copies and therefore
offer shared storage. Readers publish the arrays once and perform no later
mutation.

`readPng` and `readJpeg` write into caller-provided buffers and report the byte
count. The caller controls the buffer lifetime. Manually assembled regions
and planes can declare borrowed storage or caller-provided storage. Borrowed
views require their separate owner to keep the bytes alive. Default
constructed storage provenance is unspecified.

## Coordinates

`originX` and `originY` identify the region in the selected image level.
They are image coordinates, not CRS coordinates.

For a native component plane, `ImagePlane.originX/Y` are integer indices in
that plane's storage grid. `referenceOffsetX/Y` retain the fractional
position of the first stored plane sample relative to the requested
reference-grid boundary. With spacing `h/v` derived from the component
sampling factors, the first sample position is:

```text
referenceX = originX * h + referenceOffsetX
referenceY = originY * v + referenceOffsetY
```

The offsets are exact rationals. An odd crop therefore cannot silently lose
subsampling phase through integer division. `PlaneSamplingGeometry.status`
must be `known` before a consumer treats the source phase as usable;
`unavailable`, `unsupported`, `conflicting` and `invalid` are explicit
non-interpretable states.

The public `sampleCenter(origin, index, spacing, offset)` helper evaluates
the same equation without floating-point rounding:

```text
referencePosition = (origin + index) * spacing + offset
```

It returns an invalid rational for zero spacing or an invalid offset. The
helper reports coordinates only; it never chooses a siting convention or
performs resampling.

## Layout

`ImageRegionInfo` describes the byte layout explicitly:

- `sampleFormat` identifies the native sample representation;
- `componentCount` identifies the number of technical components;
- `layout` distinguishes interleaved and planar storage;
- stride fields are byte strides and must be nonzero for an explicitly
  strided region.

### Numeric representation and source signalling

`SampleRepresentation` keeps the logical unsigned, signed or float type
separate from bit depth, physical packing and byte order. The existing
`SampleFormat` continues to describe the decoded format. TIFF can report a
signed or float declaration during inspection. Its pixel decoder still
accepts the qualified unsigned subset. Mixed or duplicate sample-format
declarations report a conflict. TIFF UInt16 stores the original byte order
in the result. JPEG component planes contain byte-aligned UInt8 samples and
carry the existing source and crop phase descriptors.

`inspectPngRepresentation` reads technical sample information without
inflating pixels. Packed gray and index values are high-bit-first and UInt16
bytes are big endian. Palette indices remain indices. Alpha reports a
declared component, color key, palette table or an explicit field state.
TIFF ExtraSamples distinguishes associated and unassociated alpha. Source
CFA signalling is visible as unsupported pending a qualified pattern and
camera-format contract.

The current decoder emits tightly packed regions. Consumers must not infer
RGB(A), alpha, NoData, radiometry, colour space or CRS semantics from the
technical component count.

TIFF inspection exposes GeoTIFF as technical presence/count metadata
(`geoKeyDirectoryCount`, `modelPixelScaleCount`, `modelTiepointCount`,
`modelTransformationCount`, and `noDataCount`). These fields deliberately do
not construct CRS objects, apply transforms, or convert NoData into masks or
alpha; those operations remain consumer/domain responsibilities.

When present, `geoKeyDirectoryValues` preserves the validated unsigned-short
GeoKeyDirectoryTag payload in source order. It is a technical directory, not a
resolved CRS. Unknown keys and consumer-specific interpretation remain
available to the caller instead of being silently discarded.

The TIFF decode result also carries `sourceInfo` for the selected IFD level.
This keeps technical compression, tiling, predictor, GeoKey, affine-tag and
NoData facts attached to the decoded region without copying them into raster
or imagery semantics. `noDataValue` preserves the source tag bytes; consumers
must choose explicitly whether and how to turn that declaration into a
validity mask.

`TiffImageInfo.geoKeyShort(keyId, value)` provides a bounded lookup for
GeoKeys whose value is an inline SHORT. The directory header and entry bounds
are validated before lookup. Keys backed by ASCII/DOUBLE/other TIFF tags are
not guessed or coerced; callers can inspect the preserved directory and tag
metadata explicitly.

The inspection result additionally exposes presence-qualified technical IDs
for GeoTIFF model type, raster type, geographic CRS and projected CRS. These
are numeric source identifiers only; resolving them into CRS definitions or
performing coordinate operations belongs above image I/O.

## Metadata discovery and transfer

`inspectImageMetadata` takes the format, complete encoded slice and a
caller-provided table. The `@safe @nogc` call reports offsets and lengths and
holds no references to the input. The table is scratch during inspection.
Only its reported prefix is usable after success. The configured byte count
and record count limit apply before unbounded metadata processing. Use
`fieldState` to distinguish a known envelope, absence in the scanned scope,
unknown state after failed inspection, unsupported data or competing
declarations.

| Container | Inspection boundary and payloads | Existing encoding paths |
|---|---|---|
| JPEG | Marker envelopes through the first scan. EXIF APP1, standard XMP APP1, IPTC image resources in APP13, ordered ICC fragments, comments and opaque records. Extended XMP is identified as unsupported. | `writeJpeg` accepts selected EXIF and assembled ICC bytes. |
| PNG | Chunk envelopes through IEND. EXIF, ICC, text including XMP and the conventional IPTC keyword, palette and transparency declarations, and unknown ancillary chunks. IDAT integrity belongs to pixel decoding. | `writePng` accepts an explicit palette and one `tEXt` value. |
| TIFF and BigTIFF | First IFD, including inline and ranged tag values. EXIF and other child IFD pointers are reported as unsupported and left untraversed. | Strip writers accept selected technical GeoKey and GDAL NoData values at their documented limits. |

`transferMetadata` applies copy, drop or reject to the caller's selection.
It copies known payload bytes in order into a separate caller-provided
destination after preflight. Unknown or unsupported records cannot be
promoted to known payloads by copying; dropping them is explicit. On rejection
or insufficient space the destination stays untouched. The caller can keep
the copied bytes independently of the encoded input and pass admissible
fields through the format-specific writer. TIFF numeric tag payloads and PNG
ICC chunk bodies retain their container encoding. JPEG ICC fragments can be
concatenated in the catalog's order when selecting them for the JPEG writer.

Pixel fidelity is independent of metadata transfer. PNG and the uncompressed
TIFF tests compare exact sample bytes. JPEG tests compare exact copied
metadata while exercising lossy encoding. Container framing and validated
byte ranges authorize byte copying only. Re-encoding still requires the
target writer's policy, and applications remain responsible for deciding
whether copied metadata describes the output pixels.

Technical references: [PNG Third Edition](https://www.w3.org/TR/2025/REC-png-3-20250624/),
[TIFF 6.0](https://www.itu.int/itudoc/itu-t/com16/tiff-fx/docs/tiff6.pdf) and
[Adobe XMP Storage in Files](https://dl.photoprism.app/pdf/specifications/20120101-Adobe_XMP_Specification_Part_3.pdf).
