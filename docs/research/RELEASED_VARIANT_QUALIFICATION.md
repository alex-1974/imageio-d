# Released PNG, JPEG and TIFF variants

[Issue #45](https://github.com/alex-1974/imageio-d/issues/45) qualifies the
released subset at `17cfd820d890e36e672c75a325ab7edf5c24aa19` and records
separate read and write decisions for extensions. The executable evidence
also covers a regression fix for baseline JPEG writer staging. Variant
coverage is independent of the [v0.1.2 release record][release].

## Read and write decisions

| Variant | Read evidence and current outcome | Write evidence and current outcome | Consumer and decision |
|---|---|---|---|
| PNG RGBA8 and Adam7 | Non-interlaced native rows match Pillow exactly. Adam7 IHDR and `tEXt` inspect successfully through dedicated APIs. The unified inspector and both pixel reads report `unsupportedRepresentation`. A 1×3 witness also exercises empty passes in the independent decoder. | Baseline output reopens losslessly with its text. The writer emits interlace method 0 and exposes no Adam7 option. | Defer Adam7 in each direction until an editor supplies an interlaced interchange requirement. Track the existing [PNG editor gate][png-editor]. |
| Baseline and progressive JPEG | Baseline grayscale compares native planes with Pillow. The valid grayscale SOF2 witness currently reports `malformedInput` in unified inspection and pixel reads. The pinned codec skips SOF2 and rejects SOS without a supported frame. The separate metadata reader preserves the EXIF bytes. | Baseline gray output reopens with bounded pixel error and exact EXIF. The writer emits SOF0 and exposes no progressive option. | Prioritize a small progressive read slice for an editor with reproducible SOF2 inputs. Track the diagnostic distinction between valid unsupported SOF2 and corrupt data along with that slice. Defer progressive writing separately. |
| Adobe CMYK JPEG | Independent four-component APP14 transform-0 witness reports `unsupportedRepresentation` for unified inspection and pixel reads. The separate metadata reader exposes EXIF. | Four components return `unsupportedRepresentation` with zero published bytes. | Defer both directions pending a print or editing consumer that needs four stored components and can supply a colour policy. Adobe YCCK has its own admission. |
| Wider TIFF samples and layouts | Big-endian signed Int16, Float32 and planar RGB16 in Classic TIFF and BigTIFF expose technical declarations. Unified whole-image and window readers report `unsupportedRepresentation`. No support conclusion follows for mixed component widths or other planar layouts. | Unified 32-bit writes return `unsupportedRepresentation`; the capability reports the unsigned 8-/16-bit chunky strip subset. The [bounded writer work][writer] remains the common record. | Qualify the exact stored values a scientific or RAW consumer needs. Keep strip/tile, compression, differing component widths and sample interpretation as separate choices. The [camera RAW work][raw] contains the narrow mosaic experiments. |
| Classic TIFF and BigTIFF SubIFDs | Tag 330 and child count are visible. Independent fixtures confirm the multistrip root and a window crossing a strip boundary. Child-only NoData stays outside the root metadata. Capability discovery exposes no SubIFD traversal. | Writers expose no child-directory construction. | Defer child traversal and creation separately. A consumer must identify a requirement for tag-330 overviews or masks. Existing `NextIFD` overview selection is part of the [GeoTIFF reader work][georead]. |
| GeoTIFF and COG | Scientific handoff passes for tiled UInt16 DEFLATE Sentinel-2 data, including a bounded remote window and overview selection. Follow [#3–#10][georead] and [Dunia integration][dunia]. | The native TIFF writer supports the declared GeoKey directory and NoData fields. The application adapter exports with the crop affine and GDAL. Native affine tag serialization and COG layout are deferred. | Prioritize the confirmed COG read and scientific handoff. Admit a native GeoTIFF writer for a concrete export requirement, then consider a COG writer as an independent layout gate. |

No editor application has run these variant fixtures. The existing editor
probes and this archive consumer provide reproducible API evidence. Record any
real editor's source, operation, loss policy and reopen result in the relevant
gate and cross-link [issue #31][contracts]. For scientific use, the
[consumer validation][handoff] already records the released imagery-d/raster-d
packages and the application adapter. Repeating the Sentinel-2 B02 run through
those packages with DMD 2.111.0, LDC 1.42.0 and GDAL 3.13.3 confirmed one native
tile, overview 1 and 121 ranges (1,704,100 of 117,459,629 bytes). Both exports
matched the independent 252×252 UInt16 crop at `(5402, 5702)`, EPSG:32612 and
the NoData value 0. The sample SHA-256 was
`18ca5dca64882e98efedbe7321c6e3ac4e4ad0734386898a02186fd5bbecb431`.
Deployment in Dunia remains tracked in [#25][dunia].

## Candidate slices for later admission

Each slice needs a consumer, separately measured read or write evidence and
DMD/LDC archive results. Input fixtures should be generated or redistributable,
with a pinned reference revision and a recorded licence. The codec and
interpretation boundaries follow the [Pure-D decision][pure-d] and the existing
[format admission requirements][admission].

| First useful scope | Independent verification and failure gate |
|---|---|
| Read Adam7 RGBA8; separately write Adam7 RGBA8 to a sink | Use the [PNG Third Edition][png-spec] pass geometry and a pinned libpng or Pillow reopen. Compare every channel and alpha byte, including narrow images with empty passes. Preserve supported raw colour and text declarations under the editor's loss policy. Exercise truncated pass rows, bad CRCs, malformed pass payloads and encoded, output and scratch ceilings. A writer must test partial acceptance and preserve chunk ordering. |
| Read grayscale SOF2; independently qualify a progressive writer | Use [ITU-T T.81][jpeg-spec] and pinned libjpeg-turbo with the same encoded input and stored coordinates. Compare native planes against a stated tolerance and copy EXIF/ICC envelopes explicitly. Bound coefficient storage, scan counts and dimensions. Cover invalid scan order, spectral ranges, restarts and truncation. Writing needs its own scan, sink, metadata and quality checks. |
| Read Adobe APP14 transform-0, 8-bit CMYK native planes; independently qualify writing | Compare raw four-component order and polarity with libjpeg-turbo, keeping APP14 and ICC declarations explicit. Bound plane, pixel and marker budgets. Test missing or conflicting transforms, truncated entropy and independently reopened output. Leave conversions to the consumer's colour layer. |
| Read one uncompressed scientific sample profile, such as signed Int16 strips | Use [TIFF 6.0][tiff-spec], [BigTIFF][bigtiff-spec] and tifffile/GDAL. Verify exact negative samples, byte order, sample type, NoData bytes and a cross-strip window. Test truncated strip data, inconsistent type/depth and overflow in row and byte counts. Qualify float, planar and mixed samples separately. A writer needs independent reopen with an explicit on-disk SampleFormat and declared loss behavior. |
| Read one reduced-resolution tag-330 child | Use independently written Classic/BigTIFF witnesses with differing root and child metadata, and compare the selected child and its window with tifffile or GDAL. Bound depth, entry count and ranges. Test self-reference, cycles, duplicate or out-of-range child offsets and truncated arrays before admitting traversal. Writing needs its own directory-link and partial-publication evidence. |
| Write a native north-up UInt16 GeoTIFF; separately write a tiled COG profile | Begin with consumer-provided GeoKeys, raw scale/tiepoint and NoData. Check stored tags, pixels, pixel-area convention and affine with GDAL. Reject inconsistent counts and unsupported losses before publication. For a COG, also verify IFD and block ordering, ranges and overview layout against [OGC COG 1.0][cog-spec] and the [GDAL COG validator][cog-validator]. Measure an actual range reader and reopen after export. |

## Reproducible checks and measurements

Install the [pinned reference packages](../../tests/format-admission/released-variants/requirements.txt)
into a Python environment. Run the clean Git-archive consumer from this
repository with GNU time, DUB 1.40.0 and the named compiler versions.

```sh
python3 -m pip install --only-binary=:all: -r tests/format-admission/released-variants/requirements.txt
python3 tools/check-format-admission.py --suite released-variants --compiler dmd \
    --cell dmd-2.111.0 --extended --seed 45 --output evidence/variants-dmd
python3 tools/check-format-admission.py --suite released-variants --compiler ldc2 \
    --cell ldc-1.41.0 --extended --seed 45 --output evidence/variants-ldc
experiments/geotiff_handoff/check.sh --sentinel
```

Pillow 12.3.0 with libjpeg-turbo 3.1.4.1 and zlib 1.3.2, plus tifffile
2026.3.3 and NumPy 2.4.6, validate generated fixtures whose
[hashes are pinned](../../tests/format-admission/released-variants/corpus.sha256).
The generated corpus contains synthetic pixels and technical declarations.
The Sentinel-2 run uses the separately pinned public object described in the
consumer record. The reference packages and GDAL run outside the Pure-D
package. CI artifacts contain both compiler receipts and fixture, failure,
oracle and performance logs. PR runs use 128 bounded Adam7 one-bit mutations
and every strict prefix of that seed input. The scheduled job uses 4,096
mutations. The checks also record empty output on rejection, encoded and
output limits, TIFF scratch limits, metadata loss policy and seven bytes
accepted by a short sink.

The 257×193 baseline JPEG save test and 128×128 single full-size JPEG BigTIFF
tile both exposed a staging reservation below the pinned encoder's padded MCU
bound. The shared baseline writer now reserves that bound, including metadata
markers, and checks it against its configured output budget and codec limit
before allocating. BigTIFF retains its separate final container budget. Pillow
reopens the baseline output and the JPEG tile extracted by tifffile. The
same-file gray-plane maximum allowed delta is 3 against Pillow. Source-to-reopen
thresholds are maximum 16 and mean 2.5 at baseline quality 90, and maximum 25
and mean 3 for the tile at quality 75. Those thresholds apply to these fixtures.

The optimized LDC runs the public PNG and JPEG APIs over memory, including
allocation. Each workload warms up and times three PNG writes or 12 calls for
the other cases in each of three separate processes. Keep the median
nanoseconds per image, bytes and process peak RSS.
Pillow times the same read inputs and writes the same 257×193 RGBA8 or gray
rows with matching text or EXIF. Fixture I/O and reopen validation are outside
the timed interval. The reference writer uses PNG compression level 6 and
JPEG quality 90. The PNG writer in imageio-d uses filter 0 and the pinned
provider's fixed-Huffman LZ77 path behind `encodeZlibStored`. On this fixture it
emits 208,977 bytes. Pillow chooses filters 1 and 4 and emits 7,425 bytes. The
oracle reports filter sets, the initial Deflate block type and encoded sizes
alongside elapsed time. The existing [PNG filter and compression probes][png-bench]
found shorter encodes with the bounded hash-chain provider on a separate
128×128 RGB8 fixture. A candidate for the released writer needs an equivalent
output and a memory and size comparison on an editor's images.

Both JPEG writers use quality 90 and their own entropy tables. The current
suite measures full public calls. The [paired JPEG kernel benchmark][jpeg-bench]
found lower median encode time with the packed entropy writer on several
images, with byte-identical output in those comparisons. Separate profiles
sampled a material FDCT share. Paired dense and sparse IDCT timings varied
with the workload and host drift. Carry forward those controls and the
same-file pixel tolerance when isolating a new entropy or DCT candidate.

[admission]: FORMAT_ADMISSION.md
[handoff]: CONSUMER_VALIDATION.md
[jpeg-bench]: JPEG_BENCHMARK_METHOD.md
[png-editor]: PNG_EDITOR_GATE.md
[png-bench]: PNG_RW_BASELINE.md
[pure-d]: ../adr/0001-pure-d-native-direction.md
[raw]: CAMERA_RAW_RESEARCH.md
[georead]: https://github.com/alex-1974/imageio-d/issues/3
[writer]: https://github.com/alex-1974/imageio-d/issues/24
[dunia]: https://github.com/alex-1974/imageio-d/issues/25
[release]: https://github.com/alex-1974/imageio-d/issues/29
[contracts]: https://github.com/alex-1974/imageio-d/issues/31
[png-spec]: https://www.w3.org/TR/png-3/
[jpeg-spec]: https://www.itu.int/rec/T-REC-T.81
[tiff-spec]: https://www.adobe.com/support/downloads/dng/dng_sdk.html
[bigtiff-spec]: https://libtiff.gitlab.io/libtiff/specification/bigtiff.html
[cog-spec]: https://www.ogc.org/standards/ogc-cloud-optimized-geotiff/
[cog-validator]: https://gdal.org/en/stable/programs/gdal_driver_cog_validate.html
