# DNG and camera RAW native sample interchange

[Issue #43](https://github.com/alex-1974/imageio-d/issues/43) separates native
mosaic I/O from rendering and qualifies DNG before vendor formats. Its
research baseline is `600bb54`. This experiment builds on `985613c` and
models a photo or scientific editor importing a recorded sensor mosaic,
processing it elsewhere and exporting another DNG with explicit metadata
loss. A production gate still needs a downstream editor and its own files,
performance targets and metadata requirements.

## Decisions by format and direction

| Format | Read | Write |
|---|---|---|
| DNG | **Go for research** with one uncompressed, rectangular Bayer mosaic in Classic TIFF strips, either in IFD0 or one direct SubIFD. Verified on a packed 10-bit Canon CHDK capture and a synthetic big-endian UInt16 multi-strip image. The DNG unpacker accepts MSB-first 10/12/14-bit rows and 16-bit words in TIFF byte order. The middle packed widths have no separate DNG-camera admission. | **Go for research** with one little-endian 16-bit CFA IFD and one uncompressed strip. Preserve sample values and the declared technical subset. Defer a general DNG writer, including lossless or lossy compression, tiles, previews, private data and profiling extensions. |
| Nikon NEF | **Go for research** on D3S uncompressed 4288×2844 mosaics, corroborated by the 12- and 14-bit camera originals. The 12-bit mode uses packed rows. The 14-bit mode stores 14 significant bits in big-endian words. Defer compressed variants, maker-note-dependent calibration and other Nikon models and modes. | **Defer.** A separate consumer and evidence for maker data, technical metadata and independently reopened output would be required. |
| Canon CR2 | **Defer.** Qualify a specific camera's TIFF-derived directories, strip/slice order, lossless JPEG and RAW versus sRAW/mRAW representation. The Canon camera in this experiment wrote CHDK DNG. | **Defer.** This gate covers DNG export from a decoded mosaic. |
| Canon CR3 | **Defer.** Qualify Canon's ISOBMFF structures, item/track selection, CRX decoding and RAW versus C-RAW using separate fixtures. Use [the container research](MODERN_STILLS_RESEARCH.md) to scope the reusable box layer. | **Defer.** Require the writer's container, multiple-image and codec guarantees independently. |
| Sony ARW | **Defer.** Qualify each camera's uncompressed, compressed and lossless variants, including packing and maker-note-derived parameters. | **Defer.** Require a specific independent reader and preservation contract. |
| Fujifilm RAF | **Defer.** Qualify the envelope, mosaic layout (Bayer or X-Trans as applicable), strip and compression variants and the embedded preview separately. | **Defer.** Require a qualified layout, profile and metadata contract. |
| Olympus/OM System ORF | **Defer.** Qualify model-specific headers, packed rows, compression and maker-note metadata separately. | **Defer.** Require a preservation contract and independent reopen. |
| Panasonic RW2 | **Defer.** Qualify TIFF-derived structure and model-specific packing, compression and active-area declarations. | **Defer.** Require explicit consumer and writer evidence for the selected mode. |
| Other camera formats | **Defer by camera and mode.** Use public specifications where available and independent comparisons before claiming support. | **Defer by format and direction.** |

Nikon documents separate uncompressed, lossless-compressed and compressed
D3S modes and two bit depths. The storage distinction above is based on the
two real uncompressed files and the oracle comparison. Existing camera
matrices show why model and mode belong in the admission record. See
[Nikon D3S specifications](https://www.nikonusa.com/p/d3s/25466),
[LibRaw](https://github.com/LibRaw/LibRaw) and
[RawSpeed's camera matrix](https://darktable-org.github.io/rawspeed/CameraSupport.html).

## DNG sample and metadata contract

Based on [Adobe DNG 1.7.1.0 and TIFF 6.0](https://www.adobe.com/support/downloads/dng/dng_sdk.html),
the research reader first checks Classic TIFF framing, DNGVersion and
DNGBackwardVersion. It locates exactly one CFA image with a full-resolution
subfile declaration and accepts just a root directory and a bounded list of
direct child directories. A preview is a separate image. The chosen native
raster comes from the mosaic IFD. The DNG tags are interpreted as follows.

| Tags | Scope and disposition |
|---|---|
| ImageWidth, ImageLength, BitsPerSample, SampleFormat, SamplesPerPixel, FillOrder, PlanarConfiguration, Compression, Predictor, RowsPerStrip, StripOffsets, StripByteCounts | Validate representation and ranges before unpacking. The archive consumer owns one compact UInt16 region in little-endian byte order, carrying the original sample precision separately. No numeric rescaling or black subtraction occurs. Writes repackage the same values as 16-bit samples with one strip. |
| CFARepeatPatternDim, CFAPattern, CFAPlaneColor, CFALayout | Rectangular 2×2 Bayer and canonical RGB index order. Explicit pattern entries are retained and emitted. The format's default RGB plane indices apply when CFAPlaneColor is omitted. A layout, pattern or plane mapping outside the profile requires separate evidence. |
| BlackLevel, BlackLevelRepeatDim, WhiteLevel | Require one declared black level and one white level for the DNG profile. Preserve their numeric values, including rational black level. Spatial or per-plane offsets, nonlinear tables and calibration deltas have separate gates. The D3S probe leaves unstated black/white values unresolved. |
| Orientation, ActiveArea, DefaultCropOrigin, DefaultCropSize | Preserve declarations and check crop geometry. Return the full stored array, including margins. Applying orientation, crop or CFA phase shifts to a presented view is consumer work. |
| UniqueCameraModel, ColorMatrix1, CalibrationIlluminant1, AsShotNeutral | Read declared camera metadata and preserve signed/unsigned rational values. Writing requires the complete declared calibration tuple and model. This boundary does not derive a camera matrix, white balance or RGB rendering. |
| OpcodeList1 and other processing metadata | Recognize the Canon fixture's optional FixBadPixelsConstant opcode structurally. Skip its action for native-sample comparison. The writer discards that opcode only with permission to lose metadata. Other OpcodeList1 variants and linearization or black-level deltas are outside the decode slice. |
| Preview, EXIF, XMP, MakerNote, private tags, camera profiles and remaining metadata | Unhandled fields and additional directories constitute metadata loss. Re-export defaults to rejecting such a source before the first sink call. Explicit `allowLoss` yields `partiallyPreserved`. A re-export of an already restricted writer file can report `preserved`. |

The probe reuses the TIFF header reader and neutral `ImageRegion` result.
The writer reuses TIFF dimension and byte-budget planning. The standard
TIFF reader also checks the bytes of emitted uncompressed DNG rasters.
The narrower experimental directory walk selects a CFA SubIFD and reads
packed strip declarations, which the ordinary TIFF path does not qualify.
BigTIFF, recursive IFDs, tiles, multi-image layouts, linear/demosaiced DNG,
compression and window reads remain future gates. DNG compression 7 can
mean lossless JPEG, which is independent of the existing baseline JPEG path.
JPEG XL compression and other DNG 1.7 extensions need their own evidence.

The production ownership boundary follows [ADR 0001](../adr/0001-pure-d-native-direction.md),
[ADR 0006](../adr/0006-image-io-for-imagery.md) and
[ADR 0007](../adr/0007-shared-transport-boundary.md). ImageIO owns encoded
structure and native sample transfer. Transport owns byte access. A reusable
compressed-bitstream primitive goes to compression-d only once a specific
consumer gap is demonstrated. Demosaicing, colour science, radiometry and
camera profiles remain consumer work. The research executable adds no core
runtime dependencies or public format capabilities.

## Independent verification and provenance

The [fixture manifest](../../tests/format-admission/camera-raw/fixtures.json)
pins the four CC0 camera originals from [raw.pixls.us](https://raw.pixls.us/),
including exact download URLs, lengths and SHA-256 digests. The admission
suite checks those digests before using the files. A caller can point
`IMAGEIO_CAMERA_FIXTURES` at a local cache containing the same originals.
The CI artifacts retain the fixture manifest, oracle hashes and outputs.
Original files are fetched on demand and omitted from uploaded artifacts.

- Canon PowerShot A410 CHDK DNG, catalog 1327, reads all 3,344,640
  samples from its packed 10-bit SubIFD. The RGB thumbnail remains separate.
  The source declares RGGB, a black level of 31, a white level of 1023,
  active area `[6, 2, 1558, 2090]`, and camera calibration.
- Nikon D3S NEF, catalog 5208 and 5205, reads all 12,195,072 samples per
  file. LibRaw agrees byte for byte with the canonical little-endian sample
  representation for both depths. Metadata verification covers stored CFA,
  dimensions, depth and orientation. LibRaw may supply camera defaults
  outside those encoded facts.
- Blackmagic Pocket Cinema Camera DNG, catalog 2433, has tiled JPEG and
  linearization. Tifffile identifies that variation independently. The
  prototype rejects it with a typed unsupported result and empty output.
- Tifffile 2026.3.3 independently writes a 65×49 big-endian UInt16 mosaic
  with four strips and a shorter final strip. Both TIFF and LibRaw check
  the D writer's output on the synthetic and Canon inputs. LibRaw 0.22.2
  through rawpy 0.28.0 compares every unrendered value. The oracle compares
  calibration rationals, levels, CFA, orientation, active area and crop
  tags with the external sources. No preview is synthesized from the sensor.

The executable checks exact encoded, pixel and output budgets, truncated
resources, short writes, allowed and rejected metadata loss, and bounded
seeded mutations. The reader limits each directory to 512 entries and
accepts at most 16 direct child directories. Its variable output allocation
is bounded by the pixel and byte budgets. The writer preflights its emitted
bytes and reports accepted bytes on short sink transfers. The native-sample
oracle opens only pinned originals and independently valid fixtures.
DMD 2.111.0 and LDC 1.41.0 run 128 mutations per PR compiler and 4,096 per
scheduled compiler. The experiments qualify native fidelity and structural
bounds. A future production gate must measure time, RSS, per-strip costs
and read amplification on editor files.

```sh
python3 -m pip install --only-binary=:all: -r tests/format-admission/camera-raw/requirements.txt
python3 tools/check-format-admission.py --suite camera-raw --compiler dmd \
    --cell dmd-2.111.0 --output evidence/format-admission/camera-raw-dmd
python3 tools/check-format-admission.py --suite camera-raw --compiler ldc2 \
    --cell ldc-1.41.0 --output evidence/format-admission/camera-raw-ldc --extended
```
