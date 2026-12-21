/** Build-wide codec selection. Ordinary D builds include all codecs. */
module imageio.core.selection;

version (ImageIOSelectCodecs)
{
    version (ImageIOTiff) package(imageio) enum tiffEnabled = true;
    else package(imageio) enum tiffEnabled = false;

    version (ImageIOPng) package(imageio) enum pngEnabled = true;
    else package(imageio) enum pngEnabled = false;

    version (ImageIOJpeg) package(imageio) enum jpegEnabled = true;
    else package(imageio) enum jpegEnabled = false;

    version (ImageIOBmp) package(imageio) enum bmpEnabled = true;
    else package(imageio) enum bmpEnabled = false;

    version (ImageIOTga) package(imageio) enum tgaEnabled = true;
    else package(imageio) enum tgaEnabled = false;

    version (ImageIONetpbm) package(imageio) enum netpbmEnabled = true;
    else package(imageio) enum netpbmEnabled = false;

    version (ImageIOQoi) package(imageio) enum qoiEnabled = true;
    else package(imageio) enum qoiEnabled = false;

    version (ImageIOGif) package(imageio) enum gifEnabled = true;
    else package(imageio) enum gifEnabled = false;

    version (ImageIOIcons) package(imageio) enum iconsEnabled = true;
    else package(imageio) enum iconsEnabled = false;
}
else
{
    package(imageio) enum tiffEnabled = true;
    package(imageio) enum pngEnabled = true;
    package(imageio) enum jpegEnabled = true;
    package(imageio) enum bmpEnabled = true;
    package(imageio) enum tgaEnabled = true;
    package(imageio) enum netpbmEnabled = true;
    package(imageio) enum qoiEnabled = true;
    package(imageio) enum gifEnabled = true;
    package(imageio) enum iconsEnabled = true;
}
