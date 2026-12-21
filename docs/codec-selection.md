# Compile-time codec selection

The default configuration, `library`, includes all nine codec families. PNG includes APNG.
TIFF covers classic TIFF and BigTIFF. BMP covers files and packed DIBs.

| DUB configuration | TIFF and BigTIFF | PNG | JPEG | BMP and DIB | TGA | Netpbm | QOI | GIF | Icons | JPEG-in-TIFF |
|---|---|---|---|---|---|---|---|---|---|---|
| `library` | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes |
| `tiff-only` | Yes | | | | | | | | | |
| `png-only` | | Yes | | | | | | | | |
| `jpeg-only` | | | Yes | | | | | | | |
| `tiff-png` | Yes | Yes | | | | | | | | |
| `tiff-jpeg` | Yes | | Yes | | | | | | | Yes |
| `png-jpeg` | | Yes | Yes | | | | | | | |
| `bmp-only` | | | | Yes | | | | | | |
| `tga-only` | | | | | Yes | | | | | |
| `bmp-tga` | | | | Yes | Yes | | | | | |
| `netpbm-only` | | | | | | Yes | | | | |
| `qoi-only` | | | | | | | Yes | | | |
| `netpbm-qoi` | | | | | | Yes | Yes | | | |
| `gif-only` | | | | | | | | Yes | | |
| `png-icons` | | Yes | | | | | | | Yes | |
| `ico-dib-only` | | | | | | | | | Yes | |

Select the library configuration in the application's manifest.

```sdl
dependency "imageio-d" path="../imageio-d"
subConfiguration "imageio-d" "tiff-only"
```

For a direct package build, use `dub build --config=tiff-only`. The DUB
configuration sets `ImageIOSelectCodecs` and the selected family identifiers
`ImageIOTiff`, `ImageIOPng`, `ImageIOJpeg`, `ImageIOBmp`, `ImageIOTga`,
`ImageIONetpbm`, `ImageIOQoi`, `ImageIOGif` and `ImageIOIcons`.
A build system that invokes
the compiler directly must use the same identifiers when compiling the
library and its consumers. Direct builds without the selection identifier
compile the full package.

## API and implementation

The package root, format enum, common read/write signatures and technical
value types are shared across configurations. The full configuration
retains the existing format-specific imports, including the JPEG plane
entry points in `imageio.tiff`. A reduced build only exposes the selected
codec entry points. Rebuild consumers when changing profiles. The profiles
share package identity, and a linked program uses one selection.

Signature detection stays available for TIFF, BigTIFF, JPEG, PNG, BMP, Netpbm, QOI, GIF, ICO and ICNS.
Explicit hints identify packed DIB and TGA. For a disabled signature-based codec, `probeImageFormat` retains the format identity and reports
`FormatProbeStatus.unavailable`. Its read and write capability records
are empty. Common inspection, read and write calls return
`unsupportedFormat`. Reduced TIFF builds still inspect technical TIFF
fields, and report a JPEG-compressed TIFF as an unsupported
representation when JPEG is absent.

The common facade dispatches to compile-time-selected adapters in
`imageio.formats`. Format-neutral metadata contracts and signature detection
live above those adapters. DUB excludes family modules from reduced builds.
The existing public module names remain the source and symbol locations of
published format-specific entry points.

Transport-d and compression-d remain the shared package dependencies.
Disabled codec implementations are excluded from linking. Shared library
code and compatibility types such as the JPEG sampling enum can still
contribute symbols.

GIF structure inspection is available across selections. GIF pixel I/O
requires the GIF family, and APNG pixel I/O requires PNG. The GIF and TIFF
families share compression-d's LZW module.

ICO DIBs require the icon family. Embedded PNG in ICO and ICNS requires
the icon and PNG families together. The `ico-dib-only` profile reports
embedded PNG ICO entries as unsupported and ICNS as unavailable.

## Verification

Run the public consumer from the clean Git archive under DMD and LDC with:

```sh
./check_codec_selection.sh
```

The check builds each profile via `subConfiguration`, checks enabled and
disabled imports, performs native read/write smoke tests, and checks
JPEG-in-TIFF with and without JPEG. GNU `nm` verifies defined codec
implementation symbols in the linked executable. The script records binary
sizes and compile/link times in the job log and in `codec-selection.log`
in the compiler matrix artifact.

The original TIFF/PNG/JPEG reference run uses Linux x86-64, DUB 1.40.0,
DMD 2.111.0 and LDC 1.41.0. It predates BMP/DIB, TGA, Netpbm, QOI, GIF and icons.
Sizes are for the unstripped executables with optimization and assertions
enabled. Times cover one forced dependency, library and consumer build
per profile, followed by linking. Dependency resolution and the consumer
test run are outside the timed interval. Each row represents one local run
per compiler.

| Profile | DMD bytes | DMD ms | LDC bytes | LDC ms |
|---|---:|---:|---:|---:|
| `library` | 3096712 | 12018 | 1695072 | 5860 |
| `tiff-only` | 3079512 | 14772 | 1614264 | 5503 |
| `png-only` | 2901944 | 10503 | 1566216 | 4813 |
| `jpeg-only` | 2900176 | 10546 | 1593632 | 4836 |
| `tiff-png` | 3133648 | 15884 | 1639856 | 5625 |
| `tiff-jpeg` | 3046712 | 14070 | 1670040 | 5670 |
| `png-jpeg` | 2989432 | 9244 | 1631976 | 4968 |
