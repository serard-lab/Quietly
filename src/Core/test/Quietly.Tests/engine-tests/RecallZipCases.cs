using Quietly;
using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;

/// <summary>Byte-exact layout, compression level and publication cases of the Recall ZIP64 transport writer.</summary>
internal static class RecallZipCases
{
    /// <summary>One member as an independent reader finds it in the local header, its data and its descriptor.</summary>
    private sealed record Member(string Name, ushort Method, uint Crc, byte[] Data, long RawLength);

    /// <summary>Registers the transport writer cases.</summary>
    /// <param name="test">Existing independent assertion runner.</param>
    public static async Task RunAsync(Func<string, Func<Task>, Task> test)
    {
        await test("Recall transports lay out every ZIP64 field and compress each member at its exact zlib level", async () =>
        {
            string work = Directory.CreateTempSubdirectory("quiet-recall-zip-layout-").FullName;
            try
            {
                string capture = Path.Combine(work, "capture"); Directory.CreateDirectory(capture);
                byte[] manifest = "{\"Version\":1,\"Name\":\"é\"}"u8.ToArray(), events = Journal();
                File.WriteAllBytes(Path.Combine(capture, "manifest.json"), manifest); File.WriteAllBytes(Path.Combine(capture, "events.bin"), events);
                var outputs = new HashSet<string>(StringComparer.Ordinal);
                for (int level = 0; level <= 9; level++)
                {
                    string destination = Path.Combine(work, $"exact-{level}.zip");
                    var report = await RecallZipWriter.WriteAsync(capture, destination, level);
                    byte[] zip = File.ReadAllBytes(destination);
                    Check(report.Path == destination && report.CompressionLevel == level && report.InputBytes == manifest.Length + events.Length && report.OutputBytes == zip.Length, $"level {level} reported another transport");
                    var members = ReadZip64(zip);
                    Check(members.Select(member => member.Name).SequenceEqual(["manifest.json", "events.bin"]), $"level {level} wrote other members");
                    foreach (var (member, original) in members.Zip([manifest, events]))
                    {
                        Check(member.Method == (level == 0 ? 0 : 8) && member.RawLength == original.Length && member.Crc == Crc32(original), $"level {level} described {member.Name} wrongly");
                        Check(member.Data.SequenceEqual(level == 0 ? original : Deflate(original, level)), $"level {level} compressed {member.Name} at another level");
                    }
                    outputs.Add(Convert.ToHexString(members[1].Data));
                }
                Check(outputs.Count >= 5, "the zlib levels produced too few distinct streams to tell them apart");
            }
            finally { Directory.Delete(work, true); }
        });

        await test("Recall transports never replace a destination and never read a linked member", async () =>
        {
            string work = Directory.CreateTempSubdirectory("quiet-recall-zip-publish-").FullName;
            try
            {
                string capture = Path.Combine(work, "capture"); Directory.CreateDirectory(capture);
                File.WriteAllText(Path.Combine(capture, "manifest.json"), "{}"); File.WriteAllBytes(Path.Combine(capture, "events.bin"), [1, 2, 3]);
                string existingFile = Path.Combine(work, "file.zip"); File.WriteAllBytes(existingFile, [9, 8, 7]);
                string existingDirectory = Path.Combine(work, "directory.zip"); Directory.CreateDirectory(existingDirectory);
                foreach (string destination in new[] { existingFile, existingDirectory })
                    await RejectAsync<IOException>("RecallDestinationExists", () => RecallZipWriter.WriteAsync(capture, destination, 0));
                Check(File.ReadAllBytes(existingFile).SequenceEqual(new byte[] { 9, 8, 7 }) && Directory.GetFileSystemEntries(existingDirectory).Length == 0, "a refused destination was touched");

                string target = Path.Combine(work, "t.zip");
                string first = RecallZipWriter.PartialPath(target), second = RecallZipWriter.PartialPath(target);
                Check(Regex.IsMatch(first, "^" + Regex.Escape(target) + @"\.[0-9a-f]{8}\.partial$") && first != second, "partial names are not unique hidden siblings: " + first);

                string complete = Path.Combine(work, "complete.partial"), published = Path.Combine(work, "published.zip");
                File.WriteAllBytes(complete, [4, 5]); File.WriteAllBytes(published, [6]);
                await RejectAsync<IOException>(null, () => { RecallZipWriter.Publish(complete, published); return Task.CompletedTask; });
                Check(File.ReadAllBytes(published).SequenceEqual(new byte[] { 6 }) && File.Exists(complete), "publication replaced a destination that appeared meanwhile");
                File.Delete(published);
                RecallZipWriter.Publish(complete, published);
                Check(File.ReadAllBytes(published).SequenceEqual(new byte[] { 4, 5 }) && !File.Exists(complete), "publication did not move the complete file");

                string linked = Path.Combine(work, "linked"); Directory.CreateDirectory(linked);
                File.WriteAllText(Path.Combine(linked, "manifest.json"), "{}");
                string outside = Path.Combine(work, "outside"); Directory.CreateDirectory(outside);
                Check(AgentScaffoldCases.TryLink(Path.Combine(linked, "events.bin"), outside), "this host cannot create a directory link");
                string refused = Path.Combine(work, "linked.zip");
                await RejectAsync<InvalidDataException>("RecallStorageLinkRejected", () => RecallZipWriter.WriteAsync(linked, refused, 0));
                Check(!File.Exists(refused) && Directory.GetFiles(work, "*.partial").Length == 0, "a refused link left a transport behind");
            }
            finally { Directory.Delete(work, true); }
        });
    }

    /// <summary>A compressible journal with enough variety that the zlib levels differ, longer than one 64 KiB buffer.</summary>
    private static byte[] Journal()
    {
        var random = new Random(4113);
        var text = new StringBuilder();
        for (int line = 0; line < 6000; line++) text.Append("record ").Append(line % 211).Append(' ').Append((char)('a' + random.Next(26))).Append(random.Next(1000)).Append('\n');
        return Encoding.UTF8.GetBytes(text.ToString());
    }

    /// <summary>Reads every fixed field of the transport, from the end of central directory back to each member.</summary>
    /// <param name="zip">Whole transport.</param>
    private static List<Member> ReadZip64(byte[] zip)
    {
        var reader = new BinaryReader(new MemoryStream(zip));
        long end = zip.Length - 22, locator = end - 20;
        reader.BaseStream.Position = end;
        Check(reader.ReadUInt32() == 0x06054b50 && reader.ReadUInt16() == 0 && reader.ReadUInt16() == 0 && reader.ReadUInt16() == 2 && reader.ReadUInt16() == 2
            && reader.ReadUInt32() == uint.MaxValue && reader.ReadUInt32() == uint.MaxValue && reader.ReadUInt16() == 0, "end of central directory");
        reader.BaseStream.Position = locator;
        Check(reader.ReadUInt32() == 0x07064b50 && reader.ReadUInt32() == 0, "ZIP64 locator signature");
        long zip64 = (long)reader.ReadUInt64();
        Check(reader.ReadUInt32() == 1 && zip64 + 56 == locator, "ZIP64 locator position");
        reader.BaseStream.Position = zip64;
        Check(reader.ReadUInt32() == 0x06064b50 && reader.ReadUInt64() == 44 && reader.ReadUInt16() == 45 && reader.ReadUInt16() == 45 && reader.ReadUInt32() == 0 && reader.ReadUInt32() == 0
            && reader.ReadUInt64() == 2 && reader.ReadUInt64() == 2, "ZIP64 end of central directory");
        long centralLength = (long)reader.ReadUInt64(), centralStart = (long)reader.ReadUInt64();
        Check(centralStart + centralLength == zip64, "central directory bounds");
        var members = new List<Member>();
        long expectedOffset = 0;
        reader.BaseStream.Position = centralStart;
        for (int index = 0; index < 2; index++)
        {
            Check(reader.ReadUInt32() == 0x02014b50 && reader.ReadUInt16() == 45 && reader.ReadUInt16() == 45 && reader.ReadUInt16() == 0x0808, "central header");
            ushort method = reader.ReadUInt16();
            Check(reader.ReadUInt16() == 0 && reader.ReadUInt16() == 0x2821, "central date");
            uint crc = reader.ReadUInt32();
            Check(reader.ReadUInt32() == uint.MaxValue && reader.ReadUInt32() == uint.MaxValue, "central sizes defer to ZIP64");
            ushort nameLength = reader.ReadUInt16();
            Check(reader.ReadUInt16() == 28 && reader.ReadUInt16() == 0 && reader.ReadUInt16() == 0 && reader.ReadUInt16() == 0 && reader.ReadUInt32() == 0 && reader.ReadUInt32() == uint.MaxValue, "central attributes");
            string name = Encoding.UTF8.GetString(reader.ReadBytes(nameLength));
            Check(reader.ReadUInt16() == 1 && reader.ReadUInt16() == 24, "central ZIP64 extra");
            long raw = (long)reader.ReadUInt64(), compressed = (long)reader.ReadUInt64(), offset = (long)reader.ReadUInt64();
            Check(offset == expectedOffset, "member offset");
            long central = reader.BaseStream.Position;
            reader.BaseStream.Position = offset;
            Check(reader.ReadUInt32() == 0x04034b50 && reader.ReadUInt16() == 45 && reader.ReadUInt16() == 0x0808 && reader.ReadUInt16() == method && reader.ReadUInt16() == 0 && reader.ReadUInt16() == 0x2821
                && reader.ReadUInt32() == 0 && reader.ReadUInt32() == uint.MaxValue && reader.ReadUInt32() == uint.MaxValue && reader.ReadUInt16() == nameLength && reader.ReadUInt16() == 20, "local header");
            Check(Encoding.UTF8.GetString(reader.ReadBytes(nameLength)) == name && reader.ReadUInt16() == 1 && reader.ReadUInt16() == 16 && reader.ReadUInt64() == 0 && reader.ReadUInt64() == 0, "local ZIP64 extra");
            byte[] data = reader.ReadBytes(checked((int)compressed));
            Check(reader.ReadUInt32() == 0x08074b50 && reader.ReadUInt32() == crc && (long)reader.ReadUInt64() == compressed && (long)reader.ReadUInt64() == raw, "data descriptor of " + name);
            expectedOffset = reader.BaseStream.Position;
            members.Add(new(name, method, crc, data, raw));
            reader.BaseStream.Position = central;
        }
        Check(expectedOffset == centralStart && reader.BaseStream.Position == zip64, "members and central directory are contiguous");
        return members;
    }

    /// <summary>Raw deflate of the bytes at one zlib level, fed in the writer's 64 KiB blocks.</summary>
    private static byte[] Deflate(byte[] data, int level)
    {
        using var memory = new MemoryStream();
        using (var deflater = new DeflateStream(memory, new ZLibCompressionOptions { CompressionLevel = level }, true))
            for (int at = 0; at < data.Length; at += 65536) deflater.Write(data, at, Math.Min(65536, data.Length - at));
        return memory.ToArray();
    }

    /// <summary>Bitwise reflected CRC-32, independent of the writer's table.</summary>
    private static uint Crc32(byte[] data)
    {
        uint crc = uint.MaxValue;
        foreach (byte value in data)
        {
            crc ^= value;
            for (int bit = 0; bit < 8; bit++) crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320u : crc >> 1;
        }
        return ~crc;
    }

    /// <summary>Requires an operation to fail with the exception type and, when given, its exact message.</summary>
    private static async Task RejectAsync<T>(string? message, Func<Task> operation) where T : Exception
    {
        bool rejected = false;
        try { await operation(); } catch (T error) when (message == null || error.Message == message) { rejected = true; }
        Check(rejected, "not refused with " + typeof(T).Name + " " + message);
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Check(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
