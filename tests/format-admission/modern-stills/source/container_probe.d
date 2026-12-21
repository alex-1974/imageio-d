/** Bounded mixed-format container experiments, built only by the admission consumer. */
module container_probe;

import imageio.io : ImageReadError, ImageWriteError, ImageWriteResult, mapSinkFailure;
import transport : ByteSink;

private alias E = ImageReadError;
private alias W = ImageWriteError;

private uint tag(string four) @safe pure nothrow @nogc
{
    return (cast(uint)four[0] << 24) | (cast(uint)four[1] << 16) | (cast(uint)four[2] << 8) | four[3];
}

struct ProbeLimits
{
    size_t encodedBytes = 16 * 1024 * 1024;
    uint boxes = 256;
    uint items = 128;
}

/// A range in the original encoded input. No slice is retained.
struct ByteRange
{
    size_t offset, length;
}

private struct Cursor
{
    size_t position;
    E error;

    ulong take(scope const(ubyte)[] bytes, uint width) @safe pure nothrow @nogc
    {
        if (error != E.none)
            return 0;
        if (width > bytes.length - position)
        {
            error = E.truncatedInput;
            return 0;
        }
        ulong value;
        foreach (byteValue; bytes[position .. position + width])
            value = (value << 8) | byteValue;
        position += width;
        return value;
    }
}

private struct Box
{
    uint kind;
    size_t body, end;
}

private E nextBox(scope const(ubyte)[] parent, ref size_t position, ref uint budget,
    bool topLevel, out Box box) @safe pure nothrow @nogc
{
    if (!budget)
        return E.sizeLimit;
    --budget;
    Cursor header = Cursor(position);
    ulong size = header.take(parent, 4);
    box.kind = cast(uint)header.take(parent, 4);
    if (size == 1)
        size = header.take(parent, 8);
    else if (size == 0 && topLevel)
        size = parent.length - position;
    if (box.kind == tag("uuid"))
    {
        header.take(parent, 8);
        header.take(parent, 8);
    }
    if (header.error != E.none)
        return header.error;
    if (size < header.position - position)
        return E.malformedInput;
    if (size > parent.length - position)
        return E.truncatedInput;
    box.body = header.position;
    box.end = position + cast(size_t)size;
    position = box.end;
    return E.none;
}

private struct Brands
{
    bool heif, hevc, avif, sequence, jxl;
}

private E readBrands(scope const(ubyte)[] body, out Brands brands) @safe pure nothrow @nogc
{
    if (body.length < 8 || body.length % 4 != 0)
        return E.malformedInput;
    if (body.length > 8 + 32 * 4)
        return E.sizeLimit;
    Cursor cursor;
    while (cursor.position < body.length)
    {
        if (cursor.position == 4) // Minor version is a number, not a compatible brand.
        {
            cursor.position += 4;
            continue;
        }
        const brand = cursor.take(body, 4);
        switch (brand)
        {
            case tag("mif1"): brands.heif = true; break;
            case tag("heic"), tag("heix"): brands.hevc = true; break;
            case tag("avif"): brands.avif = true; break;
            case tag("msf1"), tag("avis"), tag("hevc"), tag("hevx"): brands.sequence = true; break;
            case tag("jxl "): brands.jxl = true; break;
            default: break;
        }
    }
    return cursor.error;
}

private bool recordBox(ref Box field, Box box) @safe pure nothrow @nogc
{
    if (field.kind)
        return false;
    field = box;
    return true;
}

struct HeifProbe
{
    ImageReadError error = E.unsupportedFormat;
    uint primaryItem, primaryType, itemCount;
    bool avifBrand, hevcBrand;
    ByteRange codedItem;
}

private E readPrimaryType(scope const(ubyte)[] body, uint primaryItem, ProbeLimits limits,
    ref uint boxes, out uint itemCount, out uint primaryType) @safe pure nothrow @nogc
{
    Cursor cursor;
    const boxVersion = cursor.take(body, 4);
    if (cursor.error != E.none)
        return cursor.error;
    if (boxVersion > 0x01000000 || (boxVersion & 0x00ffffff) != 0)
        return E.unsupportedRepresentation;
    itemCount = cast(uint)cursor.take(body, boxVersion == 0 ? 2 : 4);
    if (cursor.error != E.none)
        return cursor.error;
    if (itemCount > limits.items)
        return E.sizeLimit;
    foreach (i; 0 .. itemCount)
    {
        Box entry;
        const error = nextBox(body, cursor.position, boxes, false, entry);
        if (error != E.none)
            return error;
        if (entry.kind != tag("infe"))
            return E.unsupportedRepresentation;
        const item = body[entry.body .. entry.end];
        Cursor fields;
        const entryVersion = fields.take(item, 1);
        fields.take(item, 3); // Item flags do not change the identifier or type layout.
        if (fields.error != E.none)
            return fields.error;
        if (entryVersion != 2 && entryVersion != 3)
            return E.unsupportedRepresentation;
        const id = fields.take(item, entryVersion == 2 ? 2 : 4);
        const protection = fields.take(item, 2);
        const kind = cast(uint)fields.take(item, 4);
        if (fields.error != E.none)
            return fields.error;
        if (fields.position == item.length || item[$ - 1] != 0)
            return E.malformedInput;
        if (id != primaryItem)
            continue;
        if (primaryType)
            return E.malformedInput;
        if (protection != 0 || (kind != tag("av01") && kind != tag("hvc1")))
            return E.unsupportedRepresentation;
        primaryType = kind;
    }
    if (cursor.position != body.length || !primaryType)
        return E.malformedInput;
    return E.none;
}

private E readPrimaryExtent(scope const(ubyte)[] body, uint primaryItem, ProbeLimits limits,
    ByteRange mdat, out ByteRange coded) @safe pure nothrow @nogc
{
    Cursor cursor;
    const boxVersion = cursor.take(body, 1);
    const flags = cursor.take(body, 3);
    const sizes = cursor.take(body, 2);
    if (cursor.error != E.none)
        return cursor.error;
    if (boxVersion > 2 || flags != 0)
        return E.unsupportedRepresentation;
    const offsetWidth = cast(uint)(sizes >> 12);
    const lengthWidth = cast(uint)((sizes >> 8) & 15);
    const baseWidth = cast(uint)((sizes >> 4) & 15);
    const indexWidth = cast(uint)(sizes & 15);
    if (offsetWidth > 8 || lengthWidth > 8 || baseWidth > 8 || indexWidth > 8
        || (boxVersion == 0 && indexWidth != 0))
        return E.unsupportedRepresentation;
    const itemCount = cursor.take(body, boxVersion == 2 ? 4 : 2);
    if (itemCount > limits.items)
        return E.sizeLimit;
    foreach (i; 0 .. itemCount)
    {
        const id = cursor.take(body, boxVersion == 2 ? 4 : 2);
        const method = boxVersion > 0 ? cursor.take(body, 2) : 0;
        const reference = cursor.take(body, 2);
        const base = cursor.take(body, baseWidth);
        const extents = cursor.take(body, 2);
        if (cursor.error != E.none)
            return cursor.error;
        if (extents > 16)
            return E.sizeLimit;
        if (id == primaryItem && (method != 0 || reference != 0 || extents != 1 || lengthWidth == 0))
            return E.unsupportedRepresentation;
        foreach (extent; 0 .. extents)
        {
            cursor.take(body, indexWidth);
            const offset = cursor.take(body, offsetWidth);
            const length = cursor.take(body, lengthWidth);
            if (cursor.error != E.none)
                return cursor.error;
            if (id != primaryItem)
                continue;
            const end = mdat.offset + mdat.length;
            if (coded.length || !length || base > end || offset > end - base)
                return E.malformedInput;
            const start = base + offset;
            if (start < mdat.offset || length > end - start)
                return E.malformedInput;
            coded = ByteRange(cast(size_t)start, cast(size_t)length);
        }
    }
    if (cursor.error != E.none)
        return cursor.error;
    return cursor.position == body.length && coded.length ? E.none : E.malformedInput;
}

HeifProbe inspectHeif(scope const(ubyte)[] data, ProbeLimits limits = ProbeLimits.init)
@safe pure nothrow @nogc
{
    if (data.length > limits.encodedBytes)
        return HeifProbe(E.sizeLimit);
    uint budget = limits.boxes;
    size_t position;
    Box ftyp;
    auto error = nextBox(data, position, budget, true, ftyp);
    if (error != E.none)
        return HeifProbe(error);
    if (ftyp.kind != tag("ftyp"))
        return HeifProbe(E.unsupportedFormat);
    Brands brands;
    error = readBrands(data[ftyp.body .. ftyp.end], brands);
    if (error != E.none)
        return HeifProbe(error);
    if (brands.sequence || (brands.avif && brands.hevc))
        return HeifProbe(E.unsupportedRepresentation);
    if (!brands.heif && !brands.hevc && !brands.avif)
        return HeifProbe(E.unsupportedFormat);
    Box meta, mdat;
    while (position < data.length)
    {
        Box box;
        error = nextBox(data, position, budget, true, box);
        if (error != E.none)
            return HeifProbe(error);
        switch (box.kind)
        {
            case tag("moov"): return HeifProbe(E.unsupportedRepresentation);
            case tag("meta"):
                if (!recordBox(meta, box))
                    return HeifProbe(E.malformedInput);
                break;
            case tag("mdat"):
                if (!recordBox(mdat, box))
                    return HeifProbe(E.unsupportedRepresentation);
                break;
            case tag("ftyp"): return HeifProbe(E.malformedInput);
            default: break;
        }
    }
    if (!meta.kind)
        return HeifProbe(E.malformedInput);
    const children = data[meta.body .. meta.end];
    Cursor metaHeader;
    const metaVersion = metaHeader.take(children, 4);
    if (metaHeader.error != E.none)
        return HeifProbe(metaHeader.error);
    if (metaVersion != 0)
        return HeifProbe(E.unsupportedRepresentation);
    position = metaHeader.position;
    Box pitm, iinf, iloc, hdlr;
    while (position < children.length)
    {
        Box box;
        error = nextBox(children, position, budget, false, box);
        if (error != E.none)
            return HeifProbe(error);
        switch (box.kind)
        {
            case tag("pitm"):
                if (!recordBox(pitm, box))
                    return HeifProbe(E.malformedInput);
                break;
            case tag("iinf"):
                if (!recordBox(iinf, box))
                    return HeifProbe(E.malformedInput);
                break;
            case tag("iloc"):
                if (!recordBox(iloc, box))
                    return HeifProbe(E.malformedInput);
                break;
            case tag("hdlr"):
                if (!recordBox(hdlr, box))
                    return HeifProbe(E.malformedInput);
                break;
            default: break;
        }
    }
    if (!pitm.kind || !iinf.kind || !iloc.kind || !hdlr.kind)
        return HeifProbe(E.malformedInput);
    const handler = children[hdlr.body .. hdlr.end];
    if (handler.length < 24)
        return HeifProbe(E.truncatedInput);
    if (handler[0 .. 4] != [0, 0, 0, 0] || handler[8 .. 12] != cast(const(ubyte)[])"pict")
        return HeifProbe(E.unsupportedRepresentation);
    const primary = children[pitm.body .. pitm.end];
    Cursor id;
    const boxVersion = id.take(primary, 4);
    if (boxVersion != 0 && boxVersion != 0x01000000)
        return HeifProbe(E.unsupportedRepresentation);
    HeifProbe result;
    result.primaryItem = cast(uint)id.take(primary, boxVersion == 0 ? 2 : 4);
    if (id.error != E.none)
        return HeifProbe(id.error);
    if (!result.primaryItem || id.position != primary.length)
        return HeifProbe(E.malformedInput);
    error = readPrimaryType(children[iinf.body .. iinf.end], result.primaryItem, limits,
        budget, result.itemCount, result.primaryType);
    if (error != E.none)
        return HeifProbe(error);
    if ((brands.avif && result.primaryType != tag("av01")) || (brands.hevc && result.primaryType != tag("hvc1")))
        return HeifProbe(E.malformedInput);
    error = readPrimaryExtent(children[iloc.body .. iloc.end], result.primaryItem, limits,
        ByteRange(mdat.body, mdat.end - mdat.body), result.codedItem);
    if (error != E.none)
        return HeifProbe(error);
    result.avifBrand = brands.avif;
    result.hevcBrand = brands.hevc;
    result.error = E.none;
    return result;
}

private immutable ubyte[12] jxlSignature = [0, 0, 0, 12, 'J', 'X', 'L', ' ', 13, 10, 0x87, 10];
private immutable ubyte[2] jxlMagic = [0xff, 0x0a];

struct JxlProbe
{
    ImageReadError error = E.unsupportedFormat;
    bool container, fragmented;
    size_t parts, metadataBoxes, codestreamBytes;
    ByteRange contiguous;
}

JxlProbe inspectJxl(scope const(ubyte)[] data, ProbeLimits limits = ProbeLimits.init)
@safe pure nothrow @nogc
{
    if (data.length > limits.encodedBytes)
        return JxlProbe(E.sizeLimit);
    if (data.length < jxlMagic.length)
        return JxlProbe(E.truncatedInput);
    if (data[0 .. 2] == jxlMagic[])
    {
        if (data.length == jxlMagic.length)
            return JxlProbe(E.truncatedInput);
        return JxlProbe(E.none, false, false, 1, 0, data.length, ByteRange(0, data.length));
    }
    const matched = data.length < jxlSignature.length ? data.length : jxlSignature.length;
    if (data[0 .. matched] != jxlSignature[0 .. matched])
        return JxlProbe(E.unsupportedFormat);
    if (matched < jxlSignature.length)
        return JxlProbe(E.truncatedInput);
    if (!limits.boxes)
        return JxlProbe(E.sizeLimit);
    uint budget = limits.boxes - 1;
    size_t position = jxlSignature.length;
    Box ftyp;
    auto error = nextBox(data, position, budget, true, ftyp);
    if (error != E.none)
        return JxlProbe(error);
    if (ftyp.kind != tag("ftyp"))
        return JxlProbe(E.malformedInput);
    Brands brands;
    error = readBrands(data[ftyp.body .. ftyp.end], brands);
    if (error != E.none)
        return JxlProbe(error);
    if (!brands.jxl)
        return JxlProbe(E.malformedInput);

    JxlProbe result;
    result.container = true;
    bool finalPart;
    while (position < data.length)
    {
        Box box;
        error = nextBox(data, position, budget, true, box);
        if (error != E.none)
            return JxlProbe(error);
        auto payload = data[box.body .. box.end];
        switch (box.kind)
        {
            case tag("jxlc"):
                if (result.parts)
                    return JxlProbe(E.malformedInput);
                finalPart = true;
                result.contiguous = ByteRange(box.body, payload.length);
                break;
            case tag("jxlp"):
                if (finalPart || payload.length < 5)
                    return JxlProbe(E.malformedInput);
                Cursor index;
                const indexAndFlag = index.take(payload, 4);
                if ((indexAndFlag & 0x7fff_ffff) != result.parts)
                    return JxlProbe(E.malformedInput);
                finalPart = (indexAndFlag >> 31) != 0;
                result.fragmented = true;
                payload = payload[4 .. $];
                break;
            case tag("Exif"), tag("xml "), tag("brob"), tag("jumb"), tag("jbrd"):
                ++result.metadataBoxes;
                continue;
            case tag("JXL "), tag("ftyp"): return JxlProbe(E.malformedInput);
            default: continue;
        }
        const remainingMagic = result.codestreamBytes >= 2 ? 0 : 2 - result.codestreamBytes;
        const check = payload.length < remainingMagic ? payload.length : remainingMagic;
        if (check && payload[0 .. check] != jxlMagic[result.codestreamBytes .. result.codestreamBytes + check])
            return JxlProbe(E.malformedInput);
        result.codestreamBytes += payload.length;
        ++result.parts;
    }
    if (!finalPart || result.codestreamBytes <= 2)
        return JxlProbe(E.truncatedInput);
    result.error = E.none;
    return result;
}

ImageWriteResult wrapJxl(ByteSink sink, scope const(ubyte)[] raw, size_t maximumOutputBytes) @safe
{
    // One finite 32-bit box, preceded by the fixed signature and file-type boxes.
    static immutable ubyte[32] preamble = [0, 0, 0, 12, 'J', 'X', 'L', ' ', 13, 10, 0x87, 10,
        0, 0, 0, 20, 'f', 't', 'y', 'p', 'j', 'x', 'l', ' ', 0, 0, 0, 0, 'j', 'x', 'l', ' '];
    enum framing = preamble.length + 8;
    if (raw.length <= jxlMagic.length)
        return ImageWriteResult(W.truncatedInput);
    if (raw[0 .. 2] != jxlMagic[])
        return ImageWriteResult(W.unsupportedRepresentation);
    if (maximumOutputBytes < framing || raw.length > maximumOutputBytes - framing
        || raw.length > uint.max - 8)
        return ImageWriteResult(W.outputLimitExceeded);
    if (sink is null)
        return ImageWriteResult(W.sinkFailure);
    auto output = new ubyte[framing + raw.length];
    output[0 .. preamble.length] = preamble[];
    const size = cast(uint)raw.length + 8;
    foreach (i; 0 .. 4)
        output[preamble.length + i] = cast(ubyte)(size >> (24 - 8 * i));
    output[preamble.length + 4 .. framing] = cast(const(ubyte)[])"jxlc";
    output[framing .. $] = raw;
    auto transfer = sink.write(output);
    if (transfer.hasError)
        return mapSinkFailure(transfer.error().bytesWritten, transfer.error().kind);
    const accepted = transfer.value().bytesWritten;
    return ImageWriteResult(accepted == output.length ? W.none : W.sinkFailure, accepted);
}
