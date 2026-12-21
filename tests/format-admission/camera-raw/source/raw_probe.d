/** Classic-TIFF camera mosaic experiment. Compiled only by the admission consumer. */
module raw_probe;

import imageio.io : ImageReadError;
import imageio.read : ImageReadLimits;
import imageio.region;
import imageio.tiff : inspectHeader, TiffInspectionError;
import transport : MemorySource;

private alias E = ImageReadError;

enum RawKind : ubyte { dng, nikonD3s }

struct Rational
{
    uint numerator, denominator;
}

struct SignedRational
{
    int numerator, denominator;
}

struct MosaicInfo
{
    RawKind kind;
    uint width, height, storedBits;
    uint orientation = 1;
    ubyte[4] cfa;
    uint[4] activeArea;           // Top, left, bottom, right in stored coordinates.
    bool hasActiveArea;
    Rational blackLevel;
    uint whiteLevel;
    Rational[2] cropOrigin, cropSize;
    bool hasCrop;
    ubyte[96] cameraModel;       // Includes the terminating NUL.
    size_t modelLength;
    SignedRational[9] colorMatrix;
    Rational[3] asShotNeutral;
    uint illuminant;
    bool hasCalibration;
    bool metadataOmitted;
}

struct RawRead
{
    ImageReadError error = E.unsupportedFormat;
    MosaicInfo info;
    ImageRegion region;
}

private uint number(scope const(ubyte)[] raw, size_t offset, uint width, bool little)
@safe pure nothrow @nogc
{
    uint result;
    foreach (i; 0 .. width)
    {
        const index = little ? width - 1 - i : i;
        result = (result << 8) | raw[offset + index];
    }
    return result;
}

private struct Directory
{
    size_t start;
    uint count;
}

private struct Value
{
    ushort type;
    uint count;
    size_t offset, length;
    @property bool present() const @safe pure nothrow @nogc { return offset != 0; }
}

private Directory readDirectory(scope const(ubyte)[] bytes, ulong offset, bool little, ref E error)
@safe pure nothrow @nogc
{
    if (error != E.none)
        return Directory.init;
    if (offset < 8)
    {
        error = E.malformedInput;
        return Directory.init;
    }
    if (offset > bytes.length || bytes.length - offset < 6)
    {
        error = E.truncatedInput;
        return Directory.init;
    }
    const start = cast(size_t)offset + 2;
    const count = number(bytes, start - 2, 2, little);
    if (count > 512)
    {
        error = E.sizeLimit;
        return Directory.init;
    }
    if (count > (bytes.length - start - 4) / 12)
    {
        error = E.truncatedInput;
        return Directory.init;
    }
    if (number(bytes, start + count * 12, 4, little) != 0)
    {
        error = E.unsupportedRepresentation;
        return Directory.init;
    }
    uint previous;
    foreach (i; 0 .. count)
    {
        const tag = number(bytes, start + i * 12, 2, little);
        if (tag <= previous)
        {
            error = E.malformedInput;
            return Directory.init;
        }
        previous = tag;
    }
    return Directory(start, count);
}

private Value value(scope const(ubyte)[] bytes, Directory dir, uint tag, bool little, ref E error)
@safe pure nothrow @nogc
{
    if (error != E.none)
        return Value.init;
    foreach (i; 0 .. dir.count)
    {
        const entry = dir.start + i * 12;
        if (number(bytes, entry, 2, little) != tag)
            continue;
        const type = number(bytes, entry + 2, 2, little);
        immutable uint[14] widths = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4];
        const count = number(bytes, entry + 4, 4, little);
        if (type >= widths.length || !widths[type] || !count)
        {
            error = E.malformedInput;
            return Value.init;
        }
        const length = cast(ulong)count * widths[type];
        const start = length <= 4 ? entry + 8 : number(bytes, entry + 8, 4, little);
        if (start > bytes.length || length > bytes.length - start)
        {
            error = E.truncatedInput;
            return Value.init;
        }
        if (start < 8)
        {
            error = E.malformedInput;
            return Value.init;
        }
        return Value(cast(ushort)type, count, start, cast(size_t)length);
    }
    return Value.init;
}

private uint element(scope const(ubyte)[] bytes, Value field, uint index, bool little)
@safe pure nothrow @nogc
{
    const width = field.type == 3 ? 2 : 4;
    return number(bytes, field.offset + index * width, width, little);
}

private uint scalar(scope const(ubyte)[] bytes, Value field, bool little, uint absent, ref E error)
@safe pure nothrow @nogc
{
    if (!field.present)
        return absent;
    if (field.count != 1 || (field.type != 3 && field.type != 4))
    {
        error = E.malformedInput;
        return absent;
    }
    return element(bytes, field, 0, little);
}

private bool shape(Value field, uint count, uint type, ref E error) @safe pure nothrow @nogc
{
    if (error != E.none)
        return false;
    if (!field.present || field.count != count || field.type != type)
    {
        error = E.unsupportedRepresentation;
        return false;
    }
    return true;
}

private Rational rational(scope const(ubyte)[] bytes, Value field, uint index, bool little)
@safe pure nothrow @nogc
{
    if (field.type != 5)
        return Rational(element(bytes, field, index, little), 1);
    const offset = field.offset + index * 8;
    return Rational(number(bytes, offset, 4, little), number(bytes, offset + 4, 4, little));
}

private bool unsignedValues(Value field, uint count, ref E error) @safe pure nothrow @nogc
{
    if (error != E.none)
        return false;
    if (!field.present || field.count != count || (field.type != 3 && field.type != 4 && field.type != 5))
    {
        error = E.unsupportedRepresentation;
        return false;
    }
    return true;
}

private bool readAscii(scope const(ubyte)[] bytes, Value field, scope const(ubyte)[] expected)
@safe pure nothrow @nogc
{
    return field.present && field.type == 2 && field.length == expected.length + 1
        && bytes[field.offset .. field.offset + expected.length] == expected
        && bytes[field.offset + expected.length] == 0;
}

private void readColor(scope const(ubyte)[] bytes, Directory root, bool little,
    ref MosaicInfo info, ref E error) @safe pure nothrow @nogc
{
    const unique = value(bytes, root, 50708, little, error);
    if (error != E.none)
        return;
    if (!unique.present || unique.type != 2 || unique.length > info.cameraModel.length
        || unique.length < 2 || bytes[unique.offset + unique.length - 1] != 0)
    {
        error = E.unsupportedRepresentation;
        return;
    }
    info.modelLength = unique.length;
    info.cameraModel[0 .. unique.length] = bytes[unique.offset .. unique.offset + unique.length];

    const matrix = value(bytes, root, 50721, little, error);
    const asShot = value(bytes, root, 50728, little, error);
    const light = value(bytes, root, 50778, little, error);
    if (!matrix.present && !asShot.present && !light.present)
        return;
    if (!shape(matrix, 9, 10, error) || !shape(asShot, 3, 5, error))
        return;
    info.illuminant = scalar(bytes, light, little, 0, error);
    if (!info.illuminant || info.illuminant > ushort.max)
    {
        error = E.unsupportedRepresentation;
        return;
    }
    foreach (i, ref coefficient; info.colorMatrix)
    {
        coefficient.numerator = cast(int)number(bytes, matrix.offset + i * 8, 4, little);
        coefficient.denominator = cast(int)number(bytes, matrix.offset + i * 8 + 4, 4, little);
        if (!coefficient.denominator)
            error = E.malformedInput;
    }
    foreach (i, ref neutral; info.asShotNeutral)
    {
        neutral = rational(bytes, asShot, cast(uint)i, little);
        if (!neutral.numerator || !neutral.denominator)
            error = E.malformedInput;
    }
    info.hasCalibration = error == E.none;
}

private void readDngLevels(scope const(ubyte)[] bytes, Directory mosaic, bool little,
    ref MosaicInfo info, ref E error) @safe pure nothrow @nogc
{
    const black = value(bytes, mosaic, 50714, little, error);
    const repeat = value(bytes, mosaic, 50713, little, error);
    const white = value(bytes, mosaic, 50717, little, error);
    if (repeat.present && (!shape(repeat, 2, 3, error) || element(bytes, repeat, 0, little) != 1
        || element(bytes, repeat, 1, little) != 1))
    {
        if (error == E.none)
            error = E.unsupportedRepresentation;
        return;
    }
    if (!unsignedValues(black, 1, error) || !white.present)
    {
        if (error == E.none)
            error = E.unsupportedRepresentation;
        return;
    }
    info.blackLevel = rational(bytes, black, 0, little);
    info.whiteLevel = scalar(bytes, white, little, 0, error);
    if (!info.blackLevel.denominator || info.whiteLevel == 0
        || info.whiteLevel > (1u << info.storedBits) - 1
        || info.blackLevel.numerator >= cast(ulong)info.whiteLevel * info.blackLevel.denominator)
    {
        error = E.malformedInput;
        return;
    }
    const active = value(bytes, mosaic, 50829, little, error);
    if (active.present)
    {
        if (!shape(active, 4, 4, error))
            return;
        foreach (i, ref edge; info.activeArea)
            edge = element(bytes, active, cast(uint)i, little);
        if (info.activeArea[0] >= info.activeArea[2] || info.activeArea[2] > info.height
            || info.activeArea[1] >= info.activeArea[3] || info.activeArea[3] > info.width)
        {
            error = E.malformedInput;
            return;
        }
        info.hasActiveArea = true;
    }
    const origin = value(bytes, mosaic, 50719, little, error);
    const extent = value(bytes, mosaic, 50720, little, error);
    if (origin.present || extent.present)
    {
        if (!unsignedValues(origin, 2, error) || !unsignedValues(extent, 2, error))
            return;
        foreach (i; 0 .. 2)
        {
            info.cropOrigin[i] = rational(bytes, origin, i, little);
            info.cropSize[i] = rational(bytes, extent, i, little);
            const left = info.cropOrigin[i];
            const length = info.cropSize[i];
            const axis = i == 0 ? info.activeArea[3] - info.activeArea[1] : info.activeArea[2] - info.activeArea[0];
            // Compare the rational sum with the integer bound without adding cross-products.
            const uint limit = info.hasActiveArea ? axis : i == 0 ? info.width : info.height;
            if (!left.denominator || !length.denominator || !length.numerator
                || cast(ulong)left.numerator > cast(ulong)limit * left.denominator
                || cast(ulong)length.numerator > cast(ulong)limit * length.denominator)
            {
                error = E.malformedInput;
                return;
            }
            const whole = left.numerator / left.denominator + cast(ulong)(length.numerator / length.denominator);
            const leftRemainder = left.numerator % left.denominator;
            const sizeRemainder = length.numerator % length.denominator;
            if (whole > limit || (whole == limit && (leftRemainder || sizeRemainder))
                || (whole + 1 == limit && cast(ulong)leftRemainder * length.denominator
                    > cast(ulong)(length.denominator - sizeRemainder) * left.denominator))
            {
                error = E.malformedInput;
                return;
            }
        }
        info.hasCrop = true;
    }
}

private bool omittedTags(scope const(ubyte)[] bytes, Directory mosaic, bool little)
@safe pure nothrow @nogc
{
    foreach (i; 0 .. mosaic.count)
    {
        switch (number(bytes, mosaic.start + i * 12, 2, little))
        {
            case 254, 256, 257, 258, 259, 262, 266, 273, 274, 277, 278, 279, 284, 339:
            case 33421, 33422:
            case 50706, 50707, 50708, 50710, 50711, 50713, 50714, 50717, 50719, 50720:
            case 50721, 50728, 50778, 50829: break;
            default: return true;
        }
    }
    return false;
}

RawRead readMosaic(scope const(ubyte)[] bytes, RawKind kind, ImageReadLimits limits = ImageReadLimits.init)
@safe
{
    if (bytes.length > limits.maximumEncodedBytes)
        return RawRead(E.sizeLimit);
    if (bytes.length < 8)
        return RawRead(E.truncatedInput);
    const header = inspectHeader(new MemorySource(bytes));
    if (!header.ok)
        return RawRead(header.error == TiffInspectionError.truncated ? E.truncatedInput : E.unsupportedFormat);
    if (header.header.bigTiff || (kind != RawKind.dng && kind != RawKind.nikonD3s))
        return RawRead(E.unsupportedRepresentation);
    const little = header.header.littleEndian;
    E error;
    const root = readDirectory(bytes, header.header.firstIfdOffset, little, error);
    if (error != E.none)
        return RawRead(error);
    const versionTag = value(bytes, root, 50706, little, error);
    if (error != E.none)
        return RawRead(error);
    if (kind == RawKind.dng)
    {
        if (!versionTag.present)
            return RawRead(E.unsupportedFormat);
        const backward = value(bytes, root, 50707, little, error);
        if (!shape(versionTag, 4, 1, error) || !shape(backward, 4, 1, error))
            return RawRead(error);
        const dngVersion = number(bytes, versionTag.offset, 4, false);
        const minimum = number(bytes, backward.offset, 4, false);
        if (minimum < 0x01000000 || minimum > dngVersion)
            return RawRead(E.malformedInput);
        if (dngVersion < 0x01000000 || dngVersion > 0x01070100 || minimum > 0x01040100)
            return RawRead(E.unsupportedRepresentation);
    }
    else if (versionTag.present || little
        || !readAscii(bytes, value(bytes, root, 271, little, error), cast(const(ubyte)[])"NIKON CORPORATION")
        || !readAscii(bytes, value(bytes, root, 272, little, error), cast(const(ubyte)[])"NIKON D3S"))
        return RawRead(error == E.none ? E.unsupportedFormat : error);

    Directory mosaic;
    if (scalar(bytes, value(bytes, root, 262, little, error), little, 0, error) == 32803)
        mosaic = root;
    const children = value(bytes, root, 330, little, error);
    if (error != E.none)
        return RawRead(error);
    if (children.present && (children.count > 16 || (children.type != 4 && children.type != 13)))
        return RawRead(children.count > 16 ? E.sizeLimit : E.unsupportedRepresentation);
    uint[16] visited;
    foreach (i; 0 .. children.count)
    {
        const offset = element(bytes, children, i, little);
        if (offset == header.header.firstIfdOffset)
            return RawRead(E.malformedInput);
        foreach (prev; visited[0 .. i])
            if (prev == offset)
                return RawRead(E.malformedInput);
        visited[i] = offset;
        const child = readDirectory(bytes, offset, little, error);
        const nested = value(bytes, child, 330, little, error);
        const photo = scalar(bytes, value(bytes, child, 262, little, error), little, 0, error);
        if (error != E.none)
            return RawRead(error);
        if (nested.present)
            return RawRead(E.unsupportedRepresentation);
        if (photo == 32803)
        {
            if (mosaic.start)
                return RawRead(E.unsupportedRepresentation);
            mosaic = child;
        }
    }
    if (!mosaic.start)
        return RawRead(E.unsupportedRepresentation);
    return decodeMosaic(bytes, kind, root, mosaic, little, limits);
}

private RawRead decodeMosaic(scope const(ubyte)[] bytes, RawKind kind, Directory root, Directory mosaic,
    bool little, ImageReadLimits limits) @safe
{
    E error;
    MosaicInfo info;
    info.kind = kind;
    info.width = scalar(bytes, value(bytes, mosaic, 256, little, error), little, 0, error);
    info.height = scalar(bytes, value(bytes, mosaic, 257, little, error), little, 0, error);
    info.storedBits = scalar(bytes, value(bytes, mosaic, 258, little, error), little, 0, error);
    const compression = scalar(bytes, value(bytes, mosaic, 259, little, error), little, 1, error);
    const samples = scalar(bytes, value(bytes, mosaic, 277, little, error), little, 1, error);
    const rows = scalar(bytes, value(bytes, mosaic, 278, little, error), little, uint.max, error);
    const fillOrder = scalar(bytes, value(bytes, mosaic, 266, little, error), little, 1, error);
    const planar = scalar(bytes, value(bytes, mosaic, 284, little, error), little, 1, error);
    const predictor = scalar(bytes, value(bytes, mosaic, 317, little, error), little, 1, error);
    const sampleFormat = scalar(bytes, value(bytes, mosaic, 339, little, error), little, 1, error);
    const offsets = value(bytes, mosaic, 273, little, error);
    const counts = value(bytes, mosaic, 279, little, error);
    const tiles = value(bytes, mosaic, 324, little, error);
    const subfile = scalar(bytes, value(bytes, mosaic, 254, little, error), little, 0, error);
    if (error != E.none)
        return RawRead(error);
    if (compression != 1 || samples != 1 || fillOrder != 1 || planar != 1 || predictor != 1
        || sampleFormat != 1 || tiles.present || subfile != 0)
        return RawRead(E.unsupportedRepresentation);
    if (kind == RawKind.nikonD3s
        ? (info.storedBits != 12 && info.storedBits != 14) || info.width != 4288 || info.height != 2844
        : info.storedBits != 10 && info.storedBits != 12 && info.storedBits != 14 && info.storedBits != 16)
        return RawRead(E.unsupportedRepresentation);
    if (!info.width || !info.height || !rows)
        return RawRead(E.malformedInput);
    const pixels = cast(ulong)info.width * info.height;
    if (pixels > limits.maximumPixels || pixels > limits.maximumOutputBytes / 2)
        return RawRead(E.sizeLimit);

    const rootOrientation = scalar(bytes, value(bytes, root, 274, little, error), little, 1, error);
    info.orientation = scalar(bytes, value(bytes, mosaic, 274, little, error), little, rootOrientation, error);
    const dimensions = value(bytes, mosaic, 33421, little, error);
    const pattern = value(bytes, mosaic, 33422, little, error);
    if (!shape(dimensions, 2, 3, error) || !shape(pattern, 4, 1, error))
        return RawRead(error);
    if (info.orientation < 1 || info.orientation > 8)
        return RawRead(E.malformedInput);
    if (element(bytes, dimensions, 0, little) != 2 || element(bytes, dimensions, 1, little) != 2)
        return RawRead(E.unsupportedRepresentation);
    info.cfa[] = bytes[pattern.offset .. pattern.offset + 4];
    const colors = value(bytes, mosaic, 50710, little, error);
    if (colors.present && (!shape(colors, 3, 1, error)
        || bytes[colors.offset .. colors.offset + 3] != [0, 1, 2]))
        return RawRead(error == E.none ? E.unsupportedRepresentation : error);
    if (scalar(bytes, value(bytes, mosaic, 50711, little, error), little, 1, error) != 1
        || !bayer(info.cfa))
        return RawRead(error == E.none ? E.unsupportedRepresentation : error);
    if (kind == RawKind.dng)
    {
        foreach (tag; [50712, 50715, 50716])
            if (value(bytes, mosaic, tag, little, error).present)
                return RawRead(E.unsupportedRepresentation);
        // CHDK records an optional FixBadPixelsConstant opcode. Native values
        // are stored unchanged, and the writer's loss check covers this opcode.
        const opcode = value(bytes, mosaic, 51008, little, error);
        if (error != E.none)
            return RawRead(error);
        if (opcode.present && (opcode.type != 7 || opcode.length != 28
            || number(bytes, opcode.offset, 4, false) != 1
            || number(bytes, opcode.offset + 4, 4, false) != 4
            || number(bytes, opcode.offset + 8, 4, false) != 0x01030000
            || number(bytes, opcode.offset + 12, 4, false) != 1
            || number(bytes, opcode.offset + 16, 4, false) != 8
            || number(bytes, opcode.offset + 24, 4, false) > 3))
            return RawRead(E.unsupportedRepresentation);
        readDngLevels(bytes, mosaic, little, info, error);
        readColor(bytes, root, little, info, error);
    }
    if (error != E.none)
        return RawRead(error);
    info.metadataOmitted = root.start != mosaic.start || omittedTags(bytes, mosaic, little);

    const bool words = info.storedBits == 16 || (kind == RawKind.nikonD3s && info.storedBits == 14);
    const rowBytes = cast(size_t)((cast(ulong)info.width * (words ? 16 : info.storedBits) + 7) / 8);
    const strips = 1 + (info.height - 1) / rows;
    if (!offsets.present || !counts.present || offsets.count != strips || counts.count != strips
        || (offsets.type != 3 && offsets.type != 4) || (counts.type != 3 && counts.type != 4))
        return RawRead(E.malformedInput);
    size_t previousEnd;
    foreach (strip; 0 .. strips)
    {
        const start = element(bytes, offsets, strip, little);
        const length = element(bytes, counts, strip, little);
        const remaining = info.height - strip * rows;
        const stripRows = remaining < rows ? remaining : rows;
        if (start > bytes.length || length > bytes.length - start)
            return RawRead(E.truncatedInput);
        if (start < 8 || start < previousEnd || length != cast(ulong)rowBytes * stripRows)
            return RawRead(E.unsupportedRepresentation);
        previousEnd = cast(size_t)start + length;
    }

    auto output = new ubyte[cast(size_t)pixels * 2];
    size_t outPos;
    const mask = (1u << info.storedBits) - 1;
    foreach (strip; 0 .. strips)
    {
        const start = element(bytes, offsets, strip, little);
        const length = element(bytes, counts, strip, little);
        size_t inPos = start;
        foreach (row; 0 .. length / rowBytes)
        {
            uint cache, buffered;
            foreach (x; 0 .. info.width)
            {
                uint sample;
                if (words)
                {
                    sample = number(bytes, inPos, 2, little);
                    inPos += 2;
                    if (sample > mask)
                        return RawRead(E.malformedInput);
                }
                else
                {
                    while (buffered < info.storedBits)
                    {
                        cache = (cache << 8) | bytes[inPos++];
                        buffered += 8;
                    }
                    buffered -= info.storedBits;
                    sample = (cache >> buffered) & mask;
                }
                output[outPos++] = cast(ubyte)sample;
                output[outPos++] = cast(ubyte)(sample >> 8);
            }
        }
    }
    ImageRegion region;
    region.info = ImageRegionInfo(info.width, info.height, 1, SampleFormat.u16, PixelLayout.interleaved,
        cast(size_t)info.width * 2, 2);
    region.info.representation = ImageRepresentation(SampleRepresentation(SampleNumericType.unsignedInteger,
        info.storedBits, SamplePacking.byteAligned, ByteOrder.littleEndian, MetadataState.known),
        MetadataState.absent, MetadataState.known, AlphaInfo(MetadataState.absent));
    region.storage = PixelStorage.owned;
    region.data = output;
    return RawRead(E.none, info, region);
}

bool bayer(ubyte[4] pattern) @safe pure nothrow @nogc
{
    return (pattern[0] == 1 && pattern[3] == 1
                && ((pattern[1] == 0 && pattern[2] == 2) || (pattern[1] == 2 && pattern[2] == 0)))
        || (pattern[1] == 1 && pattern[2] == 1
                && ((pattern[0] == 0 && pattern[3] == 2) || (pattern[0] == 2 && pattern[3] == 0)));
}
