import std.file : mkdir, remove, rmdir, tempDir;
import std.path : buildPath;
import std.uuid : randomUUID;
import transport : ByteRange, FileReader, FileSink, FileSource, ReadError;

void main() @safe
{
    auto directory = buildPath(tempDir(), "transport-file-" ~ randomUUID().toString());
    mkdir(directory);
    scope (exit) rmdir(directory);
    auto path = buildPath(directory, "Prüfdaten.bin");
    immutable ubyte[] input = [0, 0x0a, 0x0d, 0x1a, 0xff];
    auto sink = new FileSink(path);
    assert(sink.write(input).value.bytesWritten == input.length);
    sink.close();
    scope (exit) remove(path);

    auto source = new FileSource(path);
    ubyte[5] buffer;
    assert(source.read(ByteRange(0, buffer.length), buffer[]).value.bytesRead == buffer.length);
    assert(buffer[] == input);
    assert(source.readSome(3, buffer[]).value.bytesRead == 2);
    assert(buffer[0 .. 2] == input[3 .. $]);
    assert(source.readSome(input.length, buffer[]).error.kind == ReadError.endOfSource);

    auto reader = new FileReader(path);
    scope (exit) reader.close();
    assert(reader.read(buffer[0 .. 2]).value.bytesRead == 2);
    assert(buffer[0 .. 2] == input[0 .. 2]);
    assert(reader.read(buffer[]).value.bytesRead == 3);
    assert(buffer[0 .. 3] == input[2 .. $]);
    assert(reader.read(buffer[]).error.kind == ReadError.endOfSource);
}
