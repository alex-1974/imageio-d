/**
 * Format-neutral image I/O contracts.
 *
 * The package describes decoded image regions without depending on raster-d
 * or imagery-d. Format readers and transport-backed readers are added behind
 * this contract as they are admitted by the research gates.
 */
module imageio;

import imageio.core.selection : tiffEnabled, pngEnabled, jpegEnabled;

public import imageio.region;
public import imageio.animation;
public import imageio.icon;
public import imageio.webp;
public import imageio.io;
public import imageio.format;
public import imageio.metadata;
public import imageio.read;
public import imageio.tiff;
public import imageio.tiff_write;
static if (tiffEnabled)
{
    public import imageio.tiff_big_write;
    public import imageio.tiff_tile_write;
    public import imageio.tiff_deflate_write;
    public import imageio.tiff_packbits_write;
    public import imageio.tiff_lzw_write;
    static if (jpegEnabled)
        public import imageio.tiff_jpeg_write;
}
static if (pngEnabled)
{
    public import imageio.png_write;
    public import imageio.png_read;
}
public import imageio.jpeg_io;
