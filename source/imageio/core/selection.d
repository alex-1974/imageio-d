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
}
else
{
    package(imageio) enum tiffEnabled = true;
    package(imageio) enum pngEnabled = true;
    package(imageio) enum jpegEnabled = true;
}
