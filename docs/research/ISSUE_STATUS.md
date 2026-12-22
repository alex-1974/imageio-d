# Released contracts and open issues

This review compares the [v0.1.2 release][release], commit
`e066b8b052b4942f446ec277559e02ca49044c4c`, with `develop` at
[`b2d1f3d63326`][develop]. The issue assignments below use the original
acceptance criteria. The README and [capability matrix][capabilities] identify
which APIs and format variants belong to each revision.

## Publication and consumer evidence

- **Published package.** The annotated v0.1.2 tag peels to `e066b8b`, which
  also matches `main` and the commit reported by the [DUB registry][dub-info].
  An external DUB project declared only `imageio-d ==0.1.2` and ran PNG, JPEG
  and TIFF sink writes through the fetched package on DMD 2.111.0 and LDC
  1.41.0. `dub describe` resolved imageio-d from the consumer's `.dub` cache
  and reported compression-d 0.3.0, transport-d 0.2.3, containers-d 0.3.1 and
  error-d 0.4.2. These are the smoke test's resolutions. The release tree
  records transport-d 0.2.1 in its dependency selections. The published
  archive contains research files and a tracked Linux handoff executable.
  Package-content cleanup remains under [#24][24].
- **Independent oracles.** The [release PR][27] links the six-compiler DUB
  1.40.0 matrix, GDAL UInt16/multi-component and SubIFD receipts, archive
  consumer and Ddoc evidence. The qualifying PR head `cb06501` and the tagged
  commit have identical `source/`, `dub.sdl` and `dub.selections.json` trees.
  The [tagged commit checks][release-ci] and [Pages deployment][pages-ci]
  succeeded. GDAL, Pillow and the clean package consumers supply bounded
  correctness and interoperability evidence.
- **Released imagery and raster APIs.** The [handoff][consumer] added in
  [`ad00479`][57] builds with imagery-d 0.5.0, raster-d 0.5.5 and transport-d
  0.2.3 against the imageio-d checkout under test. On the real Sentinel-2 B02
  object it read the requested native UInt16 window and overview, retained a
  raster lease and exported a crop through an application adapter. GDAL
  independently verified the output. The [variant review][variants] records
  the repeated real-input comparison and its exact sample digest.
- **Application integration.** The [public Dunia observation at
  `190d210`][dunia] uses synthetic samples. Its older local PGM research is
  historical evidence. The native UInt16 COG-to-OSM/georef observation and
  application acceptance remain in [#3][3] and [#25][25]. General and
  scientific editor deployments also remain open. The handoff gate, package
  consumer and application validation cover different entry points.

## Issue-by-issue decisions

| Issue | Delivered evidence | Decision and remaining condition |
|---|---|---|
| [#1 Standalone package][1] | The [reference matrix](REFERENCE_MATRIX.md), [admission decision](ADMISSION_DECISION.md), `e3010b5` and v0.1.2 establish the bounded Pure-D package. The TIFF handoff and generated-source [M2 surrogate][consumer] exercise ownership and lifetime. | **Keep open.** PNG editor and deployed scientific/application evidence, sustained robustness work and independent-host performance remain incomplete. |
| [#2 FlashRaw evaluation][2] | `558fc10` retains the [algorithm and ownership decisions](FLASHRAW_EVALUATION.md). Bounded traversal and caller-owned output have D evidence. Packed SIMD and speculative entropy are deferred. | **Keep open.** The source review refers to moving `main`, and there is no pinned equivalent real-workload candidate comparison or fully qualified no-go record. FlashRaw remains a research reference. |
| [#3 Dunia GeoTIFF/COG requirement][3] | v0.1.2 exposes TIFF inspection and window reads. The [Sentinel handoff][57] proves bounded tiled UInt16 Predictor 2, native samples, overview selection, and technical tags through imagery/raster. | **Keep open.** Accept the actual native observation in Dunia under [#25][25]. CRS interpretation, pixel-centre policy, NoData validity and scale/offset semantics belong to the application or the imagery layer. |
| [#4 GDAL GeoKey oracle][4] | The [technical inspection fixture][inspection] checks a projected, north-up scale/tiepoint case. The [handoff oracle][handoff-oracle] checks CRS code, raster type, NoData, affine and native samples. | **Keep open.** A verified affine-matrix fixture and a complete GDAL comparison of malformed/truncated/unknown-key handling are missing. GeoKeys are technical bytes and identifiers. |
| [#5 Inspection vocabulary][5] | The [IFD inspection probe][inspection] and v0.1.2 expose dimensions, sample and block layout, predictor, raw GeoKeys, selected affine tags and NoData. `f565541` adds bounded metadata inventory and transfer on `develop`. | **Keep open.** Record the requested radiometric scale/offset field and loss or retention of unknown fields explicitly. The north-up GeoTIFF pixel scale is a spatial field. |
| [#6 Tiled UInt16 Deflate Predictor 2][6] | The [DMD/LDC GDAL comparison][tiled] and [native TIFF regression][native-regression] verify window values, word carry/wrap, and endian and stride handling. The [handoff][consumer] exercises bounded and truncated reads. | **Keep open.** A dedicated expansion-over-limit witness for this Classic TIFF Deflate tile path remains unverified. Only the declared chunky UInt16 profile is qualified here. |
| [#7 Range accounting][7] | The [local probe][local-range] checks request/byte counters and rejects an out-of-range request. The [handoff][consumer] measures real file/HTTP ranges and observes bounded payload reads. | **Keep open.** The original local source preloads the fixture. The real source evidence covers bounded reading, with overlap/missing-range and copy accounting still to consolidate for the local path. |
| [#8 Overview selection][8] | v0.1.2 `inspectLevels`, `selectLevel`, `decodeRegionAtBestLevel` and their [tests][tag-tiff] expose level, dimensions, coverage and native block/fallback cost. The [GDAL checks][overviews] compare level dimensions and the [handoff oracle][handoff-oracle] compares selected overview samples. | **Close the technical selection task.** The picker chooses the smallest linked level meeting both requested dimensions. A base-only image uses level 0 when it fits. A request exceeding all levels reports `invalidRegion`. Tag-330 SubIFD traversal and resampling are separate gates. |
| [#9 Raster handoff][9] | `31c488c` includes the historical [raster probe][raster] for stride and lifetime. [`ad00479`][57] exercises retained imagery/raster storage after input overwrite and source release, with exact UInt16 samples and NoData retained as a technical fact. | **Close the bounded handoff task.** The adapter owns CRS and validity interpretation. Native application deployment remains under [#25][25]. |
| [#10 Reproducible Sentinel fixture][10] | The [GDAL remote comparison][sentinel] links the original B02 fixture. The [recorded DMD/LDC run][consumer] pins the URI and revision, records the native UInt16 digest and compares affine, NoData, ROI and overview. | **Keep open.** The real-input receipt records requests and bytes. Add peak process residency and copy accounting for that same input/operation. |
| [#11 Plane-grid descriptor][11] | `31c488c` and `3001357` deliver exact rational phase, roles, origins and validation in the [region contract][region]. Public baseline JPEG fixtures cover native 4:2:0/4:2:2 planes. | **Keep open.** The descriptor is delivered. Decoder evidence for source-declared chroma siting and full/video-range cases is still missing, as scoped in [#12][12]. |
| [#12 Decoder geometry propagation][12] | The [published JPEG region tests][tag-tiff] and `f565541` establish native-plane metadata, odd-origin geometry and explicit unavailable state for ambiguous siting. The [JPEG ROI gate][jpeg-roi] documents indexed and fallback paths. | **Keep open.** Verify source-proven siting, full/video range, conflicts and metadata through every advertised assembly path. No default phase or inferred range from component order. |
| [#13 Geometry states][13] | The [public enums and tests][tag-region] distinguish `known`, `unavailable`, `unsupported`, `conflicting` and `invalid`. [imagery-d #173][imagery-173] records the explicit adapter evaluation. | **Keep open.** Public descriptor tests do not prove every state through decoder assembly and distinct materialization failures against a released facade. |
| [#14 Odd-origin coordinates][14] | `3001357` and [PR #19][19] cover 4:2:0/4:2:2 parity, one-pixel and boundary crops and plane offsets. The [region contract][region] defines reference versus storage origins and exact sample centres. | **Keep open.** Close the remaining end-to-end proof for source-known phase preserved across restart-index, padded stride and block assembly, rather than extrapolating from crop/reference offsets. |
| [#15 Metadata propagation and delivery][15] | [PR #19][19] and `f565541` provide reviewable geometry, representation and metadata delivery. [`check_review_scope.sh`][scope] checks generated review artifacts. | **Keep open.** Full signal/range/phase propagation across the requested paths remains unverified. The published archive also contains a tracked handoff executable, which is outside the runtime contract. |
| [#16 Imagery region delivery][16] | The [neutral contract][region], [unsupported list][unsupported] and [public tests][tag-tiff] give imagery a bounded native-plane interface. [#18][18] had a focused geometry/ROI delivery in [PR #19][19]. | **Keep open.** Full geometry/colour delivery across the listed siting and assembly cases requires the remaining [#12][12]–[#15][15] evidence. Application-side materialization remains explicit. |
| [#18 Focused integration evidence][18] | GitHub records this issue as closed by [PR #19][19]. The retained tests exercise 4:2:0 and 4:2:2 crop geometry, typed states and metadata. | **Already closed.** This evidence supports the bounded contract. The open delivery issues specify broader phases, signals and paths. |
| [#24 Bounded writer][24] | v0.1.1 released sink and atomic file entry points for the chunky TIFF slice. [GDAL TIFF writer][writer] and [imagery export][consumer] prove exact samples and selected tags. `5274e47` hardens file publication and `eae8d4b` expands the common entry point on `develop`. | **Keep open.** The published archive still ships research payloads, including `experiments/raster_handoff/imageio-raster-handoff-probe`. Arbitrary unequal/planar inputs and unsupported metadata remain explicit; the verified writer takes materialized chunky rows with explicit stride. |
| [#25 Dunia native observation][25] | The [real B02 run][consumer] verifies source revision, exact pixel/overview results, technical affine/NoData, bounded transport and imagery/raster retention. It fetched 1,704,100 of 117,459,629 bytes in 121 ranges. | **Keep open.** The [public Dunia entry point][dunia] has yet to execute the native UInt16 COG-to-OSM/georef observation in its application workflow. |
| [#29 v0.1.2 release][29] | [PR #27][27], the [published release][release], [DUB registry][dub-info], [tag checks][release-ci] and [forward merge][54] verify qualification and publication. The production tree matches the qualified candidate. | **Close the release task.** Track archive-content cleanup in [#24][24] and application validation in [#25][25]. SubIFD presence in v0.1.2 carries no child decoding claim. |

## Outstanding validation

The [release readiness checklist](RELEASE_READINESS.md) retains the acceptance
items and [#1][1] / [M7 tracking][47] carry the unresolved research scope.

- **Sustained malformed-input testing.** The [format admission gate][format-gate]
  runs seeded mutations, strict prefixes and bounded resource checks. The
  scheduled jobs extend generated cases. A sustained campaign over the public
  PNG, JPEG and TIFF parsers, with saved seeds, time and memory ceilings and
  regression fixtures for findings, remains open. Link new regression evidence
  from [#1][1] and the affected variant record.
- **Independent-host benchmarks.** [Current release-variant diagnostics][variants]
  include optimized LDC runs and reference outputs. Repeat on an independent
  controlled host with the same revision, corpus hashes, compiler/build modes
  and equivalent work. Preserve variance, throughput, peak RSS and range/copy
  accounting with the [performance record](PERFORMANCE_BASELINE.md) and [#1][1].
  The hosted compiler checks are correctness evidence. They do not establish
  an independent controlled performance comparison.
- **Real application acceptance.** Use [#25][25] for Dunia and the
  [variant qualification][variants] for new editor evidence. Keep the
  [technical handoff][consumer] and deployed workflow outcomes separately
  attributable.

[release]: https://github.com/alex-1974/imageio-d/releases/tag/v0.1.2
[dub-info]: https://code.dlang.org/api/packages/imageio-d/0.1.2/info
[develop]: https://github.com/alex-1974/imageio-d/commit/b2d1f3d63326d603f0601ece7dda4c9923b4e9e3
[release-ci]: https://github.com/alex-1974/imageio-d/actions/runs/50525058182
[pages-ci]: https://github.com/alex-1974/imageio-d/actions/runs/50525058186
[capabilities]: CAPABILITY_MATRIX.md
[consumer]: CONSUMER_VALIDATION.md
[region]: IMAGE_REGION_CONTRACT.md
[unsupported]: IMAGE_REGION_UNSUPPORTED.md
[jpeg-roi]: JPEG_ROI_GATE.md
[variants]: RELEASED_VARIANT_QUALIFICATION.md
[format-gate]: FORMAT_ADMISSION.md
[inspection]: ../../experiments/geotiff_metadata/check_inspection.sh
[tiled]: ../../experiments/geotiff_metadata/check_deflate_tile.sh
[native-regression]: ../../experiments/native_tiff_regression/check.py
[local-range]: ../../experiments/geotiff_metadata/check_range_source.sh
[overviews]: ../../experiments/geotiff_metadata/check_overviews.sh
[sentinel]: ../../experiments/geotiff_metadata/sentinel_cog_compare.sh
[raster]: ../../experiments/raster_handoff/check.sh
[writer]: ../../experiments/public_tiff_write_consumer/check.sh
[handoff-oracle]: ../../experiments/geotiff_handoff/oracle.py
[scope]: ../../check_review_scope.sh
[tag-tiff]: https://github.com/alex-1974/imageio-d/blob/v0.1.2/source/imageio/tiff.d
[tag-region]: https://github.com/alex-1974/imageio-d/blob/v0.1.2/source/imageio/region.d
[dunia]: https://github.com/alex-1974/dunia-vision-d/blob/190d21034902c1c6f8e97ab97741276619d6fa80/research/osm-observation/source/app.d
[imagery-173]: https://github.com/alex-1974/imagery-d/issues/173
[1]: https://github.com/alex-1974/imageio-d/issues/1
[2]: https://github.com/alex-1974/imageio-d/issues/2
[3]: https://github.com/alex-1974/imageio-d/issues/3
[4]: https://github.com/alex-1974/imageio-d/issues/4
[5]: https://github.com/alex-1974/imageio-d/issues/5
[6]: https://github.com/alex-1974/imageio-d/issues/6
[7]: https://github.com/alex-1974/imageio-d/issues/7
[8]: https://github.com/alex-1974/imageio-d/issues/8
[9]: https://github.com/alex-1974/imageio-d/issues/9
[10]: https://github.com/alex-1974/imageio-d/issues/10
[11]: https://github.com/alex-1974/imageio-d/issues/11
[12]: https://github.com/alex-1974/imageio-d/issues/12
[13]: https://github.com/alex-1974/imageio-d/issues/13
[14]: https://github.com/alex-1974/imageio-d/issues/14
[15]: https://github.com/alex-1974/imageio-d/issues/15
[16]: https://github.com/alex-1974/imageio-d/issues/16
[18]: https://github.com/alex-1974/imageio-d/issues/18
[19]: https://github.com/alex-1974/imageio-d/pull/19
[24]: https://github.com/alex-1974/imageio-d/issues/24
[25]: https://github.com/alex-1974/imageio-d/issues/25
[27]: https://github.com/alex-1974/imageio-d/pull/27
[29]: https://github.com/alex-1974/imageio-d/issues/29
[47]: https://github.com/alex-1974/imageio-d/issues/47
[54]: https://github.com/alex-1974/imageio-d/pull/54
[57]: https://github.com/alex-1974/imageio-d/pull/57
