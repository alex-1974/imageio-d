import imageio;
import transport : MemorySource;
import std.file : read;
import std.json;
import std.stdio : writeln;
import std.conv : to;

void main(string[] args)
{
    auto requests = parseJSON(cast(string)read(args[1]));
    JSONValue[] results;
    foreach (request; requests.array)
    {
        auto source = new MemorySource(cast(ubyte[])read(request["path"].str));
        auto inspected = inspect(source);
        JSONValue r;
        r["name"] = request["name"];
        r["inspect_ok"] = JSONValue(inspected.ok);
        r["inspect_error"] = JSONValue(to!string(inspected.error));
        r["has_sub_ifds"] = JSONValue(inspected.info.hasSubIfds);
        r["sub_ifd_count"] = JSONValue(inspected.info.subIfdCount);
        r["bits"] = JSONValue(inspected.info.bitsPerSample);
        r["little"] = JSONValue(inspected.info.header.littleEndian);
        r["big"] = JSONValue(inspected.info.header.bigTiff);
        JSONValue[] windows;
        foreach (window; request["windows"].array)
        {
            size_t[4] xywh;
            foreach (i; 0..4) xywh[i] = cast(size_t) window[i].integer;
            auto plan = planRegion(source, xywh[0], xywh[1], xywh[2], xywh[3]);
            auto decoded = decodeRegion(source, xywh[0], xywh[1], xywh[2], xywh[3]);
            JSONValue w;
            w["xywh"] = JSONValue(xywh[]);
            w["plan_has_sub_ifds"] = JSONValue(plan.plan.info.hasSubIfds);
            w["plan_sub_ifd_count"] = JSONValue(plan.plan.info.subIfdCount);
            w["decoded_has_sub_ifds"] = JSONValue(decoded.sourceInfo.hasSubIfds);
            w["decoded_sub_ifd_count"] = JSONValue(decoded.sourceInfo.subIfdCount);
            w["plan_ok"] = JSONValue(plan.ok);
            w["plan_error"] = JSONValue(to!string(plan.error));
            w["decoded_ok"] = JSONValue(decoded.ok);
            w["decode_error"] = JSONValue(to!string(decoded.error));
            w["plan_bytes"] = JSONValue(plan.plan.decodedBytes);
            w["encoded_bytes"] = JSONValue(plan.plan.encodedBytes);
            w["reported_bytes"] = JSONValue(decoded.decodedBytes);
            w["source_bits"] = JSONValue(decoded.sourceInfo.bitsPerSample);
            w["format"] = JSONValue(to!string(decoded.region.info.sampleFormat));
            w["layout"] = JSONValue(to!string(decoded.region.info.layout));
            w["row_stride"] = JSONValue(decoded.region.info.rowStrideBytes);
            w["sample_stride"] = JSONValue(decoded.region.info.sampleStrideBytes);
            w["plane_stride"] = JSONValue(decoded.region.info.planeStrideBytes);
            w["origin"] = JSONValue([decoded.region.originX, decoded.region.originY]);
            w["data"] = JSONValue(decoded.region.data);
            windows ~= w;
        }
        r["windows"] = JSONValue(windows);
        results ~= r;
    }
    writeln(JSONValue(results).toPrettyString);
}
