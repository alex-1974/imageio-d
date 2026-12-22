# HDR, scientific and texture format inventory

[Issue #44](https://github.com/alex-1974/imageio-d/issues/44) compares raster
serialization candidates after the bounded TIFF, JPEG and PNG work. The
issue cites develop `600bb54` as its baseline. This inventory uses develop
`cadaa05` after the camera RAW research. The
[consumer requirements](CONSUMER_READ_WRITE.md) establish prospective
scientific and general editor workflows. The GeoTIFF/COG handoff has
separate integration evidence. The inventory found no consumer supplying
an end-to-end file, workflow and metadata requirements for the formats below.

## Decisions by format and direction

The decisions apply to the Pure-D core. The external read and write checks
establish reference behavior for synthetic fixtures. A production decision
requires a consuming application's files and the normal format admission
evidence. The licensing column identifies reference software and where to
review the relevant specification and codec terms for any later admission.

| Format and consumer use | Samples and coding boundary | Technical metadata | Core read and write decision | Reference and rights |
|---|---|---|---|---|
| OpenEXR for a scientific editor's high-depth export or a compositor's named channels | HALF, FLOAT and UINT. Flat scanlines or tiles have distinct chunk layouts. Uncompressed, RLE and ZIP/ZIPS are candidates separate from PIZ, PXR24, B44, DWA and deep/multipart modes. | Preserve named channel types, data/display windows, sampling, line order, pixel aspect and declared chromaticities. Variable sample counts per pixel require a separate representation. | **Read defer. Write defer.** The first candidate is a flat, single-part FLOAT scanline image with exact native samples and independent exercise of displaced windows. Qualify lossless ZIP as a separate step. Enabling HALF or UINT requires a representation decision. | [OpenEXR file layout](https://openexr.com/en/latest/OpenEXRFileLayout.html), [reference library and BSD license](https://github.com/AcademySoftwareFoundation/openexr/blob/main/LICENSE.md). |
| Radiance HDR for HDR image interchange and environment-image import | RGBE shares an exponent across unsigned RGB components. Treat XYZE, legacy scanline encoding and channelwise RLE as distinct paths. RGBE quantization does not preserve arbitrary floats. | Preserve axis/order tokens and exposure, colour correction and primaries declarations where qualified. Rendering and light sampling belong to the consumer. | **Read defer. Write defer.** Start with `-Y +X` RGBE scanlines and a defined step-based error bound if an editor supplies source and destination fixtures. | [Radiance picture format](https://floyd.lbl.gov/radiance/refer/filefmts.pdf#page=29), [Radiance source license](https://github.com/NatLabRockies/Radiance/blob/master/License.txt). The experiment uses [imagecodecs](https://github.com/cgohlke/imagecodecs) for RGBE. |
| JPEG 2000 for high-depth raster interchange or a product that actually delivers JP2 | Separate JP2 boxes from the Part 1 codestream. Components can differ in precision, sign and subsampling. Reversible 5/3 and irreversible 9/7 transforms have separate fidelity contracts. HTJ2K also needs a separate codec gate. | Preserve component structure, colour enumeration/ICC and opacity declarations. GeoJP2/GMLJP2 and CRS interpretation need their own consumer and schema decisions. | **Read defer. Write defer.** The bounded first candidate is one reversible unsigned 16-bit grayscale image. A multiresolution or region claim needs measured tile and resolution access plus separate consumer evidence. | [ITU-T T.800](https://www.itu.int/rec/T-REC-T.800), [JPEG committee](https://jpeg.org/jpeg2000/), [OpenJPEG BSD-2-Clause reference](https://www.openjpeg.org/). Check claims for the selected profile and deployment. |
| JPEG XR for import of a legacy image collection or high-depth interchange with a named recipient | Qualify pixel-format GUIDs separately from tiled lifting, prediction and entropy coding. Integer, packed and floating-point layouts need distinct paths. | Identify TIFF-like container fields, profile, orientation, metadata offsets and alpha storage. | **Read defer. Write defer.** Start from an exact, real archive need and a single UInt16 grayscale layout. Export needs a named reader that requires this format. | [ITU-T T.832 and disclosed statements](https://www.itu.int/ITU-T/recommendations/rec.aspx?rec=13914), [jxrlib BSD license](https://github.com/4creators/jxrlib/blob/master/LICENSE). |
| FITS for native astronomical plates and scientific editor arrays | Uncompressed primary image HDU first. BITPIX distinguishes UInt8, signed integer widths and IEEE floats. Image extensions, cubes, tile-compressed images, Rice and HCOMPRESS are separate profiles. | Preserve `BITPIX`, axes, `BSCALE`, `BZERO`, `BLANK`, units and raw WCS cards within an explicit contract. The stored array and conversion to physical values are separate. | **Read defer. Write defer.** Start with one uncompressed 2-D Int16 or Float32 primary HDU when a scientific consumer identifies its required metadata and units. Astronomy analysis and WCS evaluation are outside core. | [IAU FITS 4.0](https://fits.gsfc.nasa.gov/standard40/fits_standard40aa.pdf), [CFITSIO reference](https://heasarc.gsfc.nasa.gov/fitsio/), [Astropy BSD-3-Clause license](https://github.com/astropy/astropy/blob/main/LICENSE.rst). |
| DICOM for technical exchange of encoded pixels with a domain adapter | Pixel bit width, stored bits, high bit, sign, planar layout and frames are explicit. Native transfer syntaxes are distinct from encapsulated RLE, JPEG, JPEG-LS and JPEG 2000. Other pixel data elements need separate evidence. | An adapter owns transfer-syntax and SOP-class scope, private tags, patient metadata, modality transforms and presentation. No rendering, diagnostic interpretation or clinical workflow is in core scope. | **Read defer in core. Write defer in core.** A domain adapter could qualify one permitted transfer syntax and deliver typed pixels. Writing would additionally require a separately qualified information object and policy for identifiers, tags and privacy. | NEMA 2026e [PS3.5](https://dicom.nema.org/medical/dicom/current/output/html/part05.html) and [PS3.10](https://dicom.nema.org/medical/dicom/current/output/html/part10.html), [pydicom MIT license](https://github.com/pydicom/pydicom/blob/main/LICENSE). Review the terms for each referenced codec separately. |
| DDS for CPU inspection of exported texture assets | Legacy masks/FourCC or DX10 formats. Uncompressed RGBA8 differs from BC1 through BC7, mip chains, arrays, cubemaps and volumes. | Validate packing, pitch, dimensions, format/sRGB and subresource ordering. Texture resource choice belongs to the consumer. | **Read defer. Write defer.** With a texture consumer, start with one CPU RGBA8 2-D surface and explicit channel masks. A CPU BC decoder or compressor is a separate capability. Resource upload and GPU pipeline remain outside core. | [Microsoft DDS guide](https://learn.microsoft.com/en-us/windows/win32/direct3ddds/dx-graphics-dds-pguide), [DirectXTex MIT license](https://github.com/microsoft/DirectXTex/blob/main/LICENSE). The experiment uses Pillow and the imagecodecs bcdec binding. |
| KTX2 for delivery of a texture to an asset tool | VkFormat and Data Format Descriptor define samples. The level index, buffer packing and optional supercompression are distinct from each colour or block format. Basis Universal, Zstd and zlib need separate work. | Preserve declared component layout, transfer function, orientation, swizzle and indexed levels/layers/faces. Transcoding policy and resource instantiation belong to the asset tool. | **Read defer. Write defer.** With an asset consumer, seed a CPU-only one-level RGBA8 profile with no supercompression. GPU upload, runtime transcoding policy and shader use stay outside core. | [Khronos KTX 2.0.4](https://registry.khronos.org/KTX/specs/2.0/ktxspec.v2.html), [KTX-Software and dependency licenses](https://github.com/KhronosGroup/KTX-Software/blob/main/LICENSE.md). |

Other legacy raster formats such as PFM, SGI and Sun Raster remain deferred
until a consumer names a useful read or write path. JPEG-LS and HTJ2K need
their own codestream evidence. SVG, PDF and PostScript document/vector
rendering stay outside scope. An application can supply a raster produced by
a renderer. Generic scientific datasets such as HDF5, NetCDF and Zarr need
separate dataset adapters for variable, array and coordinate selection. See
[SVG 2](https://www.w3.org/TR/SVG2/) for the vector document scope.

## Verified external read and write cases

| Format | Reference write and reopen checks |
|---|---|
| OpenEXR | OpenEXR 3.5.5 writes a single ZIP scanline part and reopens separate HALF, FLOAT and UINT channels exactly. Retains the displaced data window, independent display window, pixel aspect and comment. |
| Radiance HDR | imagecodecs writes RGBE channelwise RLE with standard `-Y +X` orientation. Reopened values differ by at most 0.375 of one exponent-dependent quantization step on the fixture. The all-zero pixel is exact. |
| JPEG 2000 | OpenJPEG 2.5.4 via imagecodecs writes reversible UInt16 JP2. Both imagecodecs and Pillow reopen every value exactly. These frontends share the OpenJPEG backend. |
| JPEG XR | jxrlib 1.1 via imagecodecs writes and reopens UInt16 grayscale at its lossless setting. All values match. |
| FITS | Astropy writes and reopens uncompressed signed Int16 and Float32 primary images. The Int16 test matches the stored payload and retains `BSCALE`, `BZERO`, `BLANK` and units. |
| DICOM | pydicom writes and reopens one synthetic UInt8 monochrome frame with Explicit VR Little Endian. Dimensions, bit fields, data and odd-length padding are checked. The fixture establishes pixel serialization and does not qualify a clinical information object. |
| DDS | Pillow writes and reopens exact uncompressed RGBA8. A separate BC1 solid-colour case with a non-block-aligned extent is reproduced exactly by Pillow and bcdec. It provides no general BC1 quality bound. |
| KTX2 | Khronos ktx 4.4.2 wraps an uncompressed RGBA8 base level, validates the container and extracts exact bytes. The level index and stored byte range are checked independently against the input. |

The [reference runner](../../tests/format-inventory/check_reference_io.py)
uses only synthetic samples. Its [dependency lock](../../tests/format-inventory/requirements.txt)
and [CI workflow](../../.github/workflows/format-inventory.yml) pin the tooling
and the SHA-256 of the Khronos CLI archive. The CI artifact contains the
generated fixtures and a receipt with versions, sample assertions, byte
counts and output digests. Reader and writer checks are independent of
ImageIO. A same-library round trip is recorded as such. It does not replace
cross-implementation fixtures or a future native format gate.

Run the suite with the pinned Python dependencies and the Linux x86-64
CLI from [KTX-Software v4.4.2](https://github.com/KhronosGroup/KTX-Software/releases/tag/v4.4.2).

```sh
python3 -m pip install --only-binary=:all: -r tests/format-inventory/requirements.txt
python3 tests/format-inventory/check_reference_io.py \
    --ktx /path/to/ktx --output evidence/format-inventory
```

## Boundaries for future implementation

The core continues to own encoded raster representation and neutral
`ImageRegion` sample transfer under [ADR 0001](../adr/0001-pure-d-native-direction.md),
[ADR 0006](../adr/0006-image-io-for-imagery.md) and
[ADR 0007](../adr/0007-shared-transport-boundary.md). A bounded format slice
would use transport's source/sink contracts. Its generic compression needs
would be verified against compression-d before requesting a new primitive.
The application or domain adapter owns medical interpretation, colour
science, physical-unit conversion policy, WCS/CRS transforms, vector
rendering and texture processing.

OpenEXR and FITS are candidates for the scientific editor's native-sample
flow. First obtain a real input, processing/retention path, an export
recipient and a precise metadata contract. Open individual read or write
issues only once a candidate has those requirements. Follow the
[format-admission template](FORMAT_ADMISSION.md) for malformed input,
budgets, ownership, explicit loss, compiler coverage, independent comparison
and comparable performance. The reference checks alone do not open a
native implementation issue.

GeoTIFF/COG writing and broader TIFF variant qualification remain on their
own track. Follow [#3](https://github.com/alex-1974/imageio-d/issues/3),
[#4](https://github.com/alex-1974/imageio-d/issues/4),
[#5](https://github.com/alex-1974/imageio-d/issues/5),
[#6](https://github.com/alex-1974/imageio-d/issues/6),
[#7](https://github.com/alex-1974/imageio-d/issues/7),
[#8](https://github.com/alex-1974/imageio-d/issues/8),
[#9](https://github.com/alex-1974/imageio-d/issues/9),
[#10](https://github.com/alex-1974/imageio-d/issues/10) and the
[Sentinel-2 consumer blocker #25](https://github.com/alex-1974/imageio-d/issues/25).
