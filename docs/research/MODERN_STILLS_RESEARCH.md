# HEIF, AVIF and JPEG XL research

[Issue #42](https://github.com/alex-1974/imageio-d/issues/42) asks which
container tasks belong in ImageIO and which pixel operations need a native
codec. The issue's research baseline is `600bb54`. This experiment starts
from `04c3038`, after the WebP research. It uses synthetic editor-shaped
inputs. Each proposed production gate needs a downstream consumer that
supplies its own inputs and validates a read-to-processing or export workflow.

## Decisions and consumer requirements

| Format | Read decision | Write decision |
|---|---|---|
| HEIF/ISOBMFF | **Go for container research.** Locate the direct coded primary item in one file-local extent. A catalog or importer can use this evidence to select a decoder based on the item type and confine it to the item's byte range. Defer tracks, auxiliary and derived items, property interpretation and general extent assembly. | **Defer muxing.** First identify an exporter that already produces native HEVC or AV1 items and specifies the target reader, codec configuration, dimensions and mandatory item properties. Qualify construction of `meta`, per-item associations and reference graphs separately from elementary stream encoding. |
| HEIC/HEVC | **Defer pixels.** A photo importer must supply direct HEVC examples and, if required, tiled grids and rotation from its actual source. Begin with intra-only Main Still Picture/Main 8-bit and a justified Main 10 subset. Verify native YCbCr plane precision, geometry, range, chroma and crop before any RGB conversion. Main 12 and Range Extensions need separate input and oracle evidence. | **Defer.** Require a recipient with a declared HEVC profile, subsampling, metadata-loss policy and a lossy tolerance or genuinely lossless native-sample requirement. Resolve the relevant patent and distribution terms first. Validate profiles and the HEVC configuration record by independent reopen. |
| AVIF/AV1 | **Go for primary-item extraction in research. Defer pixels.** An editor or scientific importer must identify native 8/10/12-bit grayscale or YCbCr requirements, profile and accepted operating point. Prioritize a single direct intra image and exact grayscale before multi-component conversion or derived images. | **Defer.** Require a specific still-image export target and independently verified AVIF profile. Qualify exact grayscale lossless samples first if demanded, then a lossy metric and target size on real exports. Auxiliary alpha, HDR delivery, grids, transforms and AVIF sequences have separate gates. |
| JPEG XL | **Go for research framing. Defer pixels.** An archival or scientific editor must identify whether it needs exact UInt16 samples, alpha, progressive decode, or JPEG reconstruction. Start native decode research with single-frame lossless Modular and declared 8/12/16-bit samples. VarDCT, layer composition and JPEG reconstruction have separate correctness contracts. | **Go for a research container writer accepting a caller-supplied bare codestream. Defer pixel encoding.** An archive or editor must demonstrate a metadata-preserving export, choose level, profiles and representation explicitly, and compare exact samples for lossless modes or an agreed quality metric for VarDCT. The framing experiment exercises one `jxlc` output and reopening with libjxl. |

The initial prospective consumers are the general and scientific editor
workflows from [consumer read and write](CONSUMER_READ_WRITE.md). A satellite
analysis consumer would need a separate native channel, georeferencing, and
window-cost contract. This research introduces no public codec capabilities.

## Container and representation boundaries

- HEIF builds on the ISO base media file format. `ftyp` describes compatible
  brands. The primary item is identified by `pitm`, its type by `iinf/infe`,
  its location by `iloc`, its properties by `iprp/ipco/ipma` and its item
  relationships by `iref`. An image sequence carries timed samples in
  tracks, with independent sample descriptions, timing and edit rules.
  A compatible brand alone cannot determine the primary item's codec or the
  supported layout. See [ISOBMFF](https://www.iso.org/obp/ui/en/#iso:std:iso-iec:14496:-12:ed-8:v1:en),
  [HEIF](https://www.iso.org/standard/89035.html) and the [MP4 registry](https://mp4ra.org/registered-types/brands).
- HEIC and AVIF have different elementary streams and configuration records
  (`hvcC` and `av1C`). HEVC needs NAL and parameter-set parsing, CABAC,
  prediction, transforms and in-loop filters. AV1 needs OBU and operating-point
  selection, entropy coding, intra reconstruction and in-loop filters. Keeping
  a single intra item avoids temporal reference management. Native planes,
  integer precision, chroma position, range, and explicit colour conversion
  must be qualified on their own. See [H.265](https://www.itu.int/rec/T-REC-H.265),
  [AV1](https://aomediacodec.github.io/av1-spec/) and [AVIF v1.2.0](https://aomediacodec.github.io/av1-avif/index.html).
- JPEG XL Part 1 specifies the codestream. Part 2 defines the file envelope,
  including a single `jxlc` or ordered `jxlp` fragments, and optional boxes
  such as Exif, XML, compressed metadata and JPEG reconstruction. A bare
  stream has its own signature. Modular prediction, entropy model and
  reversible transforms differ from VarDCT coefficient reconstruction and
  progressive groups. Frame references, animation, extra channels, and JPEG
  reconstruction increase scope. See the [JPEG committee work plan](https://jpeg.org/jpegxl/workplan.html),
  [Part 2](https://www.iso.org/standard/91379.html) and the
  [reference format overview](https://github.com/libjxl/libjxl/blob/v0.13.0/doc/format_overview.md).

The next metadata gates must preserve ICC payloads or CICP signalling where
applicable, and define precedence when both are available. They must separate
source numeric representation from PQ/HLG rendering, mastering and content
light metadata, and gain-map rendering. AVIF 1.2 tone-map and sample-transform
items need bounded dependency resolution and native sample comparison.
Container-level crop, rotation and mirror (`clap`, `irot`, `imir`) and JPEG XL
orientation need explicit stored-versus-display geometry. Auxiliary alpha,
premultiplication, thumbnails, depth/gain maps, overlays, multiple primary
candidates, track timing and extra JPEG XL channels each require dedicated
fixtures and explicit unsupported or loss dispositions. The fidelity gate
must cover malformed or unknown essential item properties, missing references,
contradictory bit depths, derived-item cycles and excessive decoded work.
Reference [AVIF item properties and derived items](https://aomediacodec.github.io/av1-avif/index.html#av1-image-items)
and [JPEG XL metadata and colour overview](https://ds.jpeg.org/whitepapers/jpeg-xl-whitepaper.pdf).

## Ownership and rights

ImageIO owns format inspection, validated item ordering and direction
orchestration under [ADR 0001](../adr/0001-pure-d-native-direction.md),
[ADR 0006](../adr/0006-image-io-for-imagery.md) and
[ADR 0007](../adr/0007-shared-transport-boundary.md).
It hands bounded codestream units to any later qualified native codec.
Transport owns byte access and sink outcomes. Consumers interpret colour and
image-domain meaning from neutral descriptors. A future codec returns owned
or explicitly caller-supplied native planes through the `ImageRegion`
boundary. Defer a separate HEVC, AV1 or JPEG XL package until a consumer and
maintenance case identify a reusable codec slice. Keep normative entropy,
prediction and transform machinery with that codec. A reusable compression
primitive, such as a future box-decompression requirement, needs its own
measured gap and candidate in compression-d.

The test programs invoke C/C++ reference implementations through pinned
Python wheels. These are test dependencies under the admission workflow.
No upstream code or external artwork was incorporated. The corpus comes from
repository-owned synthetic arrays.

| Family | Rights to review before a production decision |
|---|---|
| HEIF and HEVC | Review ISO patent declarations for the container/profile and HEVC patent terms for the actual intended distribution. Published patent pools include [HEVC Advance](https://accessadvance.com/licensing-programs/hevc-advance/) and [VCL Advance](https://accessadvance.com/licensing-programs/vcl-advance/). The [libheif](https://github.com/strukturag/libheif/tree/v1.21.2) oracle is LGPL with independently licensed backends, including x265. Its software license is distinct from HEVC patent licensing. |
| AV1 and AVIF | Review the [AOMedia Patent License 1.0](https://github.com/AOMediaCodec/av1-spec/blob/master/PATENTS.md), its scope and conditions, the container/profile terms, and relevant third-party claims for the deployment. [libavif](https://github.com/AOMediaCodec/libavif/tree/v1.4.2) has a separate software license and interchangeable codec backends. |
| JPEG XL | Review the [libjxl copyright license](https://github.com/libjxl/libjxl/blob/v0.13.0/LICENSE), its [additional patent grant](https://github.com/libjxl/libjxl/blob/v0.13.0/PATENTS) and applicability to a fresh implementation and distribution. The grant describes covered claims and conditions for its implementation. |

## Executable research evidence

The [archive consumer](../../tests/format-admission/modern-stills/) compiles
the Pure-D prototype without adding runtime modules or dependencies to the
library. Its input is one in-memory resource. Inspection returns offsets
and lengths and allocates no heap storage. It limits work to 16 MiB encoded,
256 boxes, 32 compatible brands, 128 item entries and 16 extents per
location entry. The HEIF probe descends only into the local `meta` and
`iinf` hierarchy. It requires a still-image handler and a direct `av01`
or `hvc1` primary item with one extent contained in a single `mdat`.
The probe treats coded payloads and unrelated item properties as opaque.

- **Read.** libheif writes and independently reopens one HEIC RGB reference.
  Its observed maximum and mean absolute errors are 3 and 0.589 sample
  levels, within fixture limits of 6 and 2. libavif writes and independently
  reopens exact 10- and 12-bit grayscale samples with BT.2020/PQ declarations.
  The D range must match every coded byte in the sole `mdat` from each
  external writer. libjxl produces bare 8- and 12-bit RGBA references and
  verifies a two-fragment fixture with intervening XML. The D probe checks
  the fragmentation order and reports its combined length.
- **Write.** The D container writer accepts trusted, standalone bare JPEG XL
  codestreams from the oracle. It copies them byte for byte to one `jxlc`
  with a finite length. It emits no optional boxes. It checks the byte
  budget before one sink call and reports accepted bytes on short writes.
  libjxl reopens both wrappers and verifies every RGBA sample, including
  stored colour under transparent alpha. HEIC and AVIF pixel writing in this
  experiment takes place in the external oracle.
- **Bounds.** Tests cover strict prefixes of boxed inputs, large-size boxes,
  64-bit item offsets, a nonzero data reference, derived primary items,
  sequence brands, invalid fragment order and a final fragment followed by
  more data. Seeded mutations check typed results and ranges within fixed
  input and record limits. The declared 64-bit ranges are checked without
  adding unchecked offsets.

Pin the corpus SHA-256 manifest and the oracle versions. Pillow-HEIF 1.3.0
links libheif 1.21.2 with x265/libde265. Imagecodecs 2026.11.11 links
libavif 1.4.2 and libjxl 0.13.0. The archive job tests DMD 2.111.0
and LDC 1.41.0 with DUB 1.40.0. It runs 128 mutations per PR compiler and
4,096 per scheduled run. The receipt includes input digests, the exact source
and dependencies, stage results and seed.

For any pixel admission, benchmark the same consumer corpus against the
matching native oracle operation. Include an 8-bit photo, 10/12-bit HDR
inputs and, where required, 16-bit lossless data. Record sample precision
and metadata loss alongside encoded size, latency, throughput, peak RSS,
scratch, copies, first-pixel or window cost, and decode amplification.
The current prototype measures structural correctness only. Pixel resource,
performance and release admission remain open.

```sh
python3 -m pip install --only-binary=:all: -r tests/format-admission/modern-stills/requirements.txt
python3 tools/check-format-admission.py --suite modern-stills --compiler dmd \
    --cell dmd-2.111.0 --output evidence/format-admission/modern-dmd
python3 tools/check-format-admission.py --suite modern-stills --compiler ldc2 \
    --cell ldc-1.41.0 --output evidence/format-admission/modern-ldc --extended
```
