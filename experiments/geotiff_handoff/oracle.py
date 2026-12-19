"""Generate the offline COG and verify the consumer export with GDAL."""

import hashlib
import json
from pathlib import Path
import sys

import numpy as np
from osgeo import gdal, osr


gdal.UseExceptions()


def spatial_reference(epsg):
    reference = osr.SpatialReference()
    reference.ImportFromEPSG(epsg)
    reference.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
    return reference


def fixture(path):
    width, height = 768, 640
    rows, columns = np.indices((height, width))
    values = (rows * 353 + columns * 271 + 512).astype(np.uint16)
    values[(rows * 3 + columns) % 17 == 0] = 0

    raster = gdal.GetDriverByName("MEM").Create("", width, height, 1, gdal.GDT_UInt16)
    raster.SetSpatialRef(spatial_reference(32612))
    raster.SetGeoTransform((300000, 10, 0, 3400020, 0, -10))
    band = raster.GetRasterBand(1)
    band.SetNoDataValue(0)
    band.WriteArray(values)
    cog = gdal.Translate(
        str(path),
        raster,
        format="COG",
        creationOptions=[
            "BLOCKSIZE=128",
            "COMPRESS=DEFLATE",
            "PREDICTOR=2",
            "RESAMPLING=NEAREST",
            "OVERVIEW_COUNT=2",
        ],
    )
    cog = None


def verify(location, output):
    receipt = json.loads((output / "handoff.json").read_text())
    gdal.SetConfigOption("GDAL_DISABLE_READDIR_ON_OPEN", "EMPTY_DIR")
    gdal.SetConfigOption("GDAL_HTTP_TIMEOUT", "30")
    gdal.SetConfigOption("GDAL_HTTP_MAX_RETRY", "2")
    source = gdal.Open("/vsicurl/" + location if location.startswith("https://") else location)
    band = source.GetRasterBand(1)
    assert source.GetMetadataItem("LAYOUT", "IMAGE_STRUCTURE") == "COG"
    assert [source.RasterXSize, source.RasterYSize] == [
        receipt["sourceWidth"],
        receipt["sourceHeight"],
    ]
    assert band.DataType == gdal.GDT_UInt16 and band.GetNoDataValue() == receipt["noData"]
    reference = spatial_reference(receipt["epsg"])
    assert source.GetSpatialRef().IsSame(reference)

    scale_x, scale_y, _ = receipt["scale"]
    tie_x, tie_y, _, world_x, world_y, _ = receipt["tiepoint"]
    origin_x = world_x - tie_x * scale_x
    origin_y = world_y + tie_y * scale_y
    assert receipt["rasterType"] == 1
    assert source.GetGeoTransform() == (origin_x, scale_x, 0, origin_y, 0, -scale_y)
    assert source.GetMetadataItem("AREA_OR_POINT") == "Area"

    x, y, width, height = receipt["crop"]
    expected = band.ReadAsArray(x, y, width, height)
    assert int(expected.sum(dtype=np.uint64)) == receipt["sum"]
    assert np.count_nonzero(expected == receipt["noData"]) == receipt["noDataCount"]
    crop = gdal.Open(str(output / "native-crop.tif"))
    cropped_band = crop.GetRasterBand(1)
    assert cropped_band.DataType == gdal.GDT_UInt16
    assert cropped_band.GetNoDataValue() == receipt["noData"]
    np.testing.assert_array_equal(cropped_band.ReadAsArray(), expected)

    window_x, window_y, window_width, window_height = receipt["window"]
    block_width, block_height = band.GetBlockSize()
    blocks_x = (window_x + window_width - 1) // block_width - window_x // block_width + 1
    blocks_y = (window_y + window_height - 1) // block_height - window_y // block_height + 1
    assert receipt["blocks"] == blocks_x * blocks_y

    window = receipt["window"]
    # The fixture and remote probe use full-resolution windows divisible by two.
    assert all(value % 2 == 0 for value in window)
    overview = band.GetOverview(receipt["overview"] - 1)
    over_x, over_y, over_width, over_height = [value // 2 for value in window]
    reference_overview = overview.ReadAsArray(over_x, over_y, over_width, over_height)
    observed_overview = gdal.Open(str(output / "overview.tif"))
    np.testing.assert_array_equal(observed_overview.ReadAsArray(), reference_overview)

    # This application-side adapter chooses a CRS and rebases the affine
    # origin after cropping. GDAL owns geospatial serialization in this probe.
    transform = (origin_x + x * scale_x, scale_x, 0, origin_y - y * scale_y, 0, -scale_y)
    vrt = gdal.GetDriverByName("VRT").CreateCopy("", crop)
    vrt.SetSpatialRef(reference)
    vrt.SetGeoTransform(transform)
    vrt.SetMetadataItem("AREA_OR_POINT", "Area")
    output_path = str(output / "georeferenced-crop.tif")
    result = gdal.GetDriverByName("GTiff").CreateCopy(output_path, vrt)
    result = None

    exported = gdal.Open(output_path)
    assert exported.GetSpatialRef().IsSame(reference)
    assert exported.GetGeoTransform() == transform
    assert exported.GetMetadataItem("AREA_OR_POINT") == "Area"
    exported_band = exported.GetRasterBand(1)
    assert exported_band.GetNoDataValue() == receipt["noData"]
    assert exported_band.DataType == gdal.GDT_UInt16
    np.testing.assert_array_equal(exported_band.ReadAsArray(), expected)
    digest = hashlib.sha256(expected.astype("<u2", copy=False).tobytes()).hexdigest()
    print(
        f"GeoTIFF {width}x{height} at ({x},{y}), EPSG:{receipt['epsg']}, "
        f"NoData pixels={receipt['noDataCount']}, UInt16 SHA256={digest}"
    )
    print(
        f"COG ranges={receipt['requests']}, bytes={receipt['bytesRead']}/{receipt['sourceBytes']}, "
        f"largest={receipt['largestRequest']}, native blocks={receipt['blocks']}, "
        f"overview={receipt['overview']}"
    )


if __name__ == "__main__":
    if sys.argv[1] == "fixture":
        fixture(Path(sys.argv[2]))
    else:
        verify(sys.argv[2], Path(sys.argv[3]))
