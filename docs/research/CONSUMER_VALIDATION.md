# `imagery-d` consumer validation

## GeoTIFF/COG handoff

The integration gate uses the released `imagery-d` 0.5.0 I/O facade,
`raster-d` 0.5.5 and `transport-d` 0.2.3 with the imageio-d checkout under
test. It calls `openTiffRegion`, `openTiffBestRegion`,
`materializeUshort` and `writeClassicTiffFile` through the public
`imagery.io` API. It uses a retained raster lease to sample and crop the
region after overwriting the decoded buffer and releasing the source handles.
The compile-time and source-byte-order checks protect the host-order UInt16
input expected by imagery-d.

```sh
experiments/geotiff_handoff/check.sh
experiments/geotiff_handoff/check.sh --sentinel
```

The CI command creates a deterministic, tiled DEFLATE Predictor-2 COG with
internal overviews, EPSG:32612 and UInt16 NoData. The second command reads the
[Sentinel-2 L2A B02 COG from issue #25](https://github.com/alex-1974/imageio-d/issues/25)
over HTTP at the Dunia window, 256 × 256 at (5400, 5700). It checks the source
length and ETag before and after the probe. Both commands exercise DMD and
LDC by default. Local outputs and structured handoff receipts are written
under the experiment's ignored `.build/` directory.

The probe distinguishes the planned compressed tile bytes from all observed
transport bytes and requests, including repeated inspection and overview
selection. It checks full-resolution and overview pixel values against
GDAL, selected overview and native tile counts, ownership after decode,
NoData as data and an explicit application count, and failure for an
out-of-bounds ROI, a truncated source and insufficient materialization
and write budgets.
A failed staged write must leave the already-written raster sample data
available to the verifier.


### Recorded Sentinel-2 run

DMD 2.111.0 and LDC 1.42.0 produced the same result against GDAL 3.13.3.
The source window touched one native tile and selected overview 1 for the
separate overview read. The observed transport issued 121 ranges and read
1,704,100 of 117,459,629 bytes, including metadata and overview reads.
The 252 × 252 GeoTIFF at source pixel origin (5402, 5702) retained UInt16,
EPSG:32612 and NoData 0. Its little-endian sample SHA-256 was
`18ca5dca64882e98efedbe7321c6e3ac4e4ad0734386898a02186fd5bbecb431`.

### Export decision

The imagery writer facade emits a bounded native TIFF raster with explicit
NoData. It hands the GeoKey directory, pixel-is-area declaration, raw scale
and tiepoint and crop coordinates to the application adapter separately.
The adapter accepts the north-up projected fixture subset, resolves the
fixture EPSG identifier and rebases the affine origin for the crop. GDAL
writes a georeferenced GeoTIFF from that raster and the adapter's transform.
The verifier reopens the export and checks the CRS, pixel-area convention,
affine transform, NoData and exact UInt16 samples against the source crop.

Imageio-d owns byte-level TIFF decoding and serialization of the currently
supported tags. Imagery-d and raster-d own native sample handoff, processing
and retained storage. The application owns interpretation of CRS and NoData,
the affine crop adjustment and the export policy. Rotation/skew, multiple
tiepoints, general CRS serialization, tiled writes and overview creation
require separate qualification.

Dunia's recorded requirement is native COG **reading**, with writing called
out as a separate gate. This validation therefore qualifies the COG reader
handoff and a consumer-owned GeoTIFF export. Native GeoTIFF affine serialization
and a COG writer remain separate admission decisions under #45 when a
consumer requires them. The GeoTIFF profile does not imply a COG layout.

### Dunia application boundary

The released imagery-d/raster-d packages and real satellite object provide
a read–process–write library consumer test against the imageio-d checkout
under test. The [public Dunia observation at `190d210`](https://github.com/alex-1974/dunia-vision-d/blob/190d21034902c1c6f8e97ab97741276619d6fa80/research/osm-observation/source/app.d)
samples a synthetic raster. The earlier local OSM-observation research at
`a83f4a3` used an 8-bit PGM and `RasterView!ubyte`. The native UInt16 COG
observation, georef/OSM integration and application acceptance remain in
[#25](https://github.com/alex-1974/imageio-d/issues/25). The
[publication check](ISSUE_STATUS.md#publication-and-consumer-evidence) separately
verifies `imageio-d` v0.1.2 through DUB. A deployed editor workflow remains open.

## Historical source/cache evidence

The isolated probe in `experiments/api_fit/source/imagery_consumer.d` models
the accepted `imagery-d` M2 rule that source revision and semantic production
bindings participate in materialization identity. It verifies:

- technical channels are not silently assigned product meaning;
- changing a semantic binding changes the materialization key;
- changing the source revision invalidates reuse;
- generated/non-file sources can use the same downstream plan shape.

The vocabulary follows `imagery-d`'s accepted Source/Resource/Revision and
materialization/cache boundary documents. No imageio-d type owns an imagery
cache, scheduler, NoData policy or radiometric conversion.

The sibling repository's real M2 source/cache/pipeline contract experiment was
also executed from its repository boundary on 2026-10-26. Both DMD and LDC
passed semantic production-key identity, single-flight, cancellation,
`RasterLease` lifetime after cache eviction, covering ROI and equal-output
execution strategies. This validates the consumer architecture and lifetime
vocabulary. At that date the experiment used a surrogate for the ImageIO
decoder boundary. The later GeoTIFF gate above exercises the ImageIO path.

The source/cache probe above and the GeoTIFF gate cover different contracts.
Semantic bindings in a real Dunia observation, source revision reuse,
generated-source bypass and cancellation/cache eviction through the
application remain application-level validation work.
