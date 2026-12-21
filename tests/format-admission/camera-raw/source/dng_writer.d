/** Uncompressed Classic DNG interchange experiment. */
module dng_writer;

import imageio.io : ImageReadError, ImageWriteError, ImageWriteOptions, ImageWriteResult, MetadataDisposition,
    MetadataPolicy, mapSinkFailure;
import imageio.tiff_write : TiffWriteInfo, tiffWriteRequirements;
import raw_probe : RawKind, RawRead, Rational, bayer;
import transport : ByteSink;

private alias W = ImageWriteError;

private void put(scope ubyte[] output, uint value, uint width) @safe
{
    foreach (i; 0 .. width)
        output[i] = cast(ubyte)(value >> (8 * i));
}

private struct Field
{
    ushort tag, type;
    uint count;
    ubyte[96] data;
    size_t length;
}

private Field numbers(ushort tag, ushort type, scope const(uint)[] values) @safe
{
    const width = type == 3 ? 2 : 4;
    Field field;
    field.tag = tag;
    field.type = type;
    field.count = cast(uint)(type == 5 || type == 10 ? values.length / 2 : values.length);
    field.length = values.length * width;
    foreach (i, value; values)
        put(field.data[i * width .. (i + 1) * width], value, width);
    return field;
}

private Field octets(ushort tag, ushort type, scope const(ubyte)[] values) @safe
{
    Field field;
    field.tag = tag;
    field.type = type;
    field.count = cast(uint)values.length;
    field.length = values.length;
    field.data[0 .. values.length] = values;
    return field;
}

private Field pairs(ushort tag, Rational[2] values) @safe
{
    return numbers(tag, 5, [values[0].numerator, values[0].denominator,
        values[1].numerator, values[1].denominator]);
}

ImageWriteResult writeDng(ByteSink sink, scope const RawRead image, ImageWriteOptions options)
@safe
{
    const info = image.info;
    if (image.error != ImageReadError.none || info.kind != RawKind.dng
        || !info.hasCalibration || info.modelLength < 2 || info.modelLength > info.cameraModel.length
        || info.cameraModel[info.modelLength - 1] != 0 || !bayer(info.cfa)
        || info.orientation < 1 || info.orientation > 8 || info.illuminant > ushort.max
        || !info.illuminant || !info.whiteLevel || info.whiteLevel > ushort.max
        || !info.blackLevel.denominator
        || info.blackLevel.numerator >= cast(ulong)info.whiteLevel * info.blackLevel.denominator)
        return ImageWriteResult(W.unsupportedRepresentation);
    if (info.metadataOmitted && options.metadata != MetadataPolicy.allowLoss)
        return ImageWriteResult(W.metadataRejected);
    if (sink is null)
        return ImageWriteResult(W.sinkFailure);
    const plan = tiffWriteRequirements(TiffWriteInfo(info.width, info.height, 1, 2, info.height));
    if (!plan.valid)
        return ImageWriteResult(plan.error);
    const pixels = plan.fileBytes - plan.pixelOffset;
    if (image.region.data.length != pixels)
        return ImageWriteResult(W.truncatedInput);
    if (options.maximumOutputBytes < pixels)
        return ImageWriteResult(W.outputLimitExceeded);

    uint[18] matrix;
    foreach (i, coefficient; info.colorMatrix)
    {
        if (!coefficient.denominator)
            return ImageWriteResult(W.unsupportedRepresentation);
        matrix[i * 2] = cast(uint)coefficient.numerator;
        matrix[i * 2 + 1] = cast(uint)coefficient.denominator;
    }
    uint[6] neutral;
    foreach (i, point; info.asShotNeutral)
    {
        if (!point.numerator || !point.denominator)
            return ImageWriteResult(W.unsupportedRepresentation);
        neutral[i * 2] = point.numerator;
        neutral[i * 2 + 1] = point.denominator;
    }

    Field[32] fields;
    size_t count;
    fields[count++] = numbers(254, 4, [0]);
    fields[count++] = numbers(256, 4, [info.width]);
    fields[count++] = numbers(257, 4, [info.height]);
    fields[count++] = numbers(258, 3, [16]);
    fields[count++] = numbers(259, 3, [1]);
    fields[count++] = numbers(262, 3, [32803]);
    const stripOffset = count;
    fields[count++] = numbers(273, 4, [0]); // Filled after planning out-of-line tags.
    fields[count++] = numbers(274, 3, [info.orientation]);
    fields[count++] = numbers(277, 3, [1]);
    fields[count++] = numbers(278, 4, [info.height]);
    fields[count++] = numbers(279, 4, [cast(uint)pixels]);
    fields[count++] = numbers(284, 3, [1]);
    fields[count++] = numbers(33421, 3, [2, 2]);
    fields[count++] = octets(33422, 1, info.cfa[]);
    fields[count++] = octets(50706, 1, [1, 3, 0, 0]);
    fields[count++] = octets(50707, 1, [1, 1, 0, 0]);
    fields[count++] = octets(50708, 2, info.cameraModel[0 .. info.modelLength]);
    fields[count++] = octets(50710, 1, [0, 1, 2]);
    fields[count++] = numbers(50711, 3, [1]);
    fields[count++] = numbers(50713, 3, [1, 1]);
    fields[count++] = numbers(50714, 5, [info.blackLevel.numerator, info.blackLevel.denominator]);
    fields[count++] = numbers(50717, 4, [info.whiteLevel]);
    if (info.hasCrop)
    {
        fields[count++] = pairs(50719, info.cropOrigin);
        fields[count++] = pairs(50720, info.cropSize);
    }
    fields[count++] = numbers(50721, 10, matrix[]);
    fields[count++] = numbers(50728, 5, neutral[]);
    fields[count++] = numbers(50778, 3, [info.illuminant]);
    if (info.hasActiveArea)
        fields[count++] = numbers(50829, 4, info.activeArea[]);

    const directoryEnd = 8 + 2 + count * 12 + 4;
    size_t sampleOffset = directoryEnd;
    foreach (ref field; fields[0 .. count])
        if (field.length > 4)
            sampleOffset += (field.length + 1) & ~cast(size_t)1;
    if (sampleOffset > options.maximumOutputBytes - pixels || pixels > uint.max - sampleOffset)
        return ImageWriteResult(W.outputLimitExceeded);
    put(fields[stripOffset].data[], cast(uint)sampleOffset, 4);

    auto output = new ubyte[sampleOffset + pixels];
    output[0 .. 4] = ['I', 'I', 42, 0];
    put(output[4 .. 8], 8, 4);
    put(output[8 .. 10], cast(uint)count, 2);
    size_t external = directoryEnd;
    foreach (index, ref field; fields[0 .. count])
    {
        const entry = 10 + index * 12;
        put(output[entry .. entry + 2], field.tag, 2);
        put(output[entry + 2 .. entry + 4], field.type, 2);
        put(output[entry + 4 .. entry + 8], field.count, 4);
        if (field.length <= 4)
            output[entry + 8 .. entry + 8 + field.length] = field.data[0 .. field.length];
        else
        {
            put(output[entry + 8 .. entry + 12], cast(uint)external, 4);
            output[external .. external + field.length] = field.data[0 .. field.length];
            external += (field.length + 1) & ~cast(size_t)1;
        }
    }
    output[sampleOffset .. $] = image.region.data;
    const outcome = sink.write(output);
    if (outcome.hasError)
        return mapSinkFailure(outcome.error().bytesWritten, outcome.error().kind);
    const accepted = outcome.value().bytesWritten;
    if (accepted != output.length)
        return ImageWriteResult(W.sinkFailure, accepted);
    return ImageWriteResult(W.none, accepted,
        info.metadataOmitted ? MetadataDisposition.partiallyPreserved : MetadataDisposition.preserved);
}
