using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using Quietly;

/// <summary>Each refusal of a ZIP import, from a byte-patched copy of a real export or a rebuilt standard ZIP.</summary>
internal static class RecallArchiveValidationCases
{
    /// <summary>Registers the cases; they need QUIETCLI_RECALL_TEST_ROOT.</summary>
    /// <param name="test">Existing companion assertion runner.</param>
    /// <param name="settings">Inert analysis settings of the written captures.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> test, RecallAnalysisSettings settings)
    {
        await test("Recall ZIP import refuses each malformed directory, entry set, manifest, state and counter", async () =>
        {
            string root = Environment.GetEnvironmentVariable("QUIETCLI_RECALL_TEST_ROOT") ?? throw new InvalidOperationException("RecallTestRootRequired");
            root = Path.Combine(root, Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            await using var writer = await RecallStore.CreateAsync(root, null, settings);
            await writer.AppendAsync("stdout", [1, 2, 3]);
            RecallCapture capture = await writer.CompleteAsync(true, new("Success", 0, "Executed"));
            string exported = Path.Combine(root, "exported.zip");
            await RecallArchive.ExportAsync(capture, exported, true, 0);
            byte[] zip64 = File.ReadAllBytes(exported);
            int end = zip64.Length - 22, locator = end - 20;
            int record = (int)BinaryPrimitives.ReadUInt64LittleEndian(zip64.AsSpan(locator + 8));
            Require(BinaryPrimitives.ReadUInt32LittleEndian(zip64.AsSpan(end + 16)) == uint.MaxValue && BinaryPrimitives.ReadUInt32LittleEndian(zip64.AsSpan(record)) == 0x06064b50, "The export is no longer a ZIP64 archive");

            string imports = Path.Combine(root, "imports");
            int number = 0;
            async Task<string> Import(byte[] bytes, long? maximum = null)
            {
                string path = Path.Combine(root, "case-" + ++number + ".zip");
                File.WriteAllBytes(path, bytes);
                try { await RecallArchive.ImportAsync(path, maximum, imports); return ""; }
                catch (Exception error) when (error is InvalidDataException or IOException) { return error.Message; }
            }
            byte[] Patch(byte[] source, int offset, ulong value, int width)
            {
                byte[] copy = (byte[])source.Clone();
                if (width == 2) BinaryPrimitives.WriteUInt16LittleEndian(copy.AsSpan(offset), (ushort)value);
                else if (width == 4) BinaryPrimitives.WriteUInt32LittleEndian(copy.AsSpan(offset), (uint)value);
                else BinaryPrimitives.WriteUInt64LittleEndian(copy.AsSpan(offset), value);
                return copy;
            }
            async Task Expect(string code, byte[] bytes, long? maximum = null)
            {
                string observed = await Import(bytes, maximum);
                Require(observed == code, "Expected " + code + ", observed '" + observed + "'");
            }

            string refused = "";
            try { await RecallArchive.ImportAsync(exported, 0, imports); } catch (ArgumentOutOfRangeException error) { refused = error.ParamName ?? ""; }
            Require(refused == "maximumBytes", "A zero budget was accepted");
            try { await RecallArchive.ImportAsync(capture.StoragePath!, 2, imports); refused = ""; } catch (InvalidDataException error) { refused = error.Message; }
            Require(refused == "RecallImportBudget", "A directory over budget was opened: " + refused);

            await Expect("RecallArchiveMultiDisk", Patch(zip64, end + 4, 1, 4));
            await Expect("RecallArchiveDirectoryMissing", Patch(zip64, end, 0, 4));
            await Expect("RecallZip64Locator", Patch(zip64, locator, 0, 4));
            await Expect("RecallZip64Offset", Patch(zip64, locator + 8, (ulong)zip64.Length, 8));
            await Expect("RecallZip64Header", Patch(zip64, record, 0, 4));
            await Expect("RecallZip64Header", Patch(zip64, record + 4, 45, 8));
            await Expect("RecallZip64Header", Patch(zip64, record + 16, 1, 8));
            await Expect("RecallZip64Entries", Patch(zip64, record + 24, 3, 8));

            // A standard ZIP of the same two entries exercises the 32-bit directory path.
            byte[] manifest, events;
            using (var source = ZipFile.OpenRead(exported))
            {
                manifest = Read(source.GetEntry("manifest.json")!);
                events = Read(source.GetEntry("events.bin")!);
            }
            byte[] Standard(params (string Name, byte[] Content)[] entries)
            {
                using var buffer = new MemoryStream();
                using (var archive = new ZipArchive(buffer, ZipArchiveMode.Create, true))
                    foreach (var (name, content) in entries)
                        using (var stream = archive.CreateEntry(name, CompressionLevel.NoCompression).Open()) stream.Write(content);
                return buffer.ToArray();
            }
            byte[] Manifest(Func<RecallJournalMetadata, RecallJournalMetadata> change) =>
                JsonSerializer.SerializeToUtf8Bytes(change(JsonSerializer.Deserialize<RecallJournalMetadata>(manifest, RecallStore.JsonOptions)!), RecallStore.JsonOptions);
            byte[] standard = Standard(("manifest.json", manifest), ("events.bin", events));
            int eocd = standard.Length - 22;
            uint size = BinaryPrimitives.ReadUInt32LittleEndian(standard.AsSpan(eocd + 12)), offset = BinaryPrimitives.ReadUInt32LittleEndian(standard.AsSpan(eocd + 16));
            Require(BinaryPrimitives.ReadUInt16LittleEndian(standard.AsSpan(eocd + 10)) == 2 && size != uint.MaxValue, "The rebuilt archive is not a standard ZIP");

            await Expect("RecallArchiveDirectoryBudget", Patch(standard, eocd + 10, 3, 2));
            await Expect("RecallArchiveDirectoryBudget", Patch(standard, eocd + 12, 9000, 4));
            await Expect("RecallArchiveDirectoryBudget", Patch(standard, eocd + 16, (ulong)standard.Length + 1, 4));
            await Expect("RecallArchiveDirectoryBudget", Patch(Patch(standard, eocd + 16, (ulong)standard.Length - 10, 4), eocd + 12, 100, 4));
            await Expect("RecallArchiveDirectoryLength", Patch(standard, eocd + 12, 40, 4));
            await Expect("RecallArchiveDirectoryLength", Patch(standard, eocd + 12, size + 10, 4));
            await Expect("RecallArchiveDirectoryEntry", Patch(standard, (int)offset, 0, 4));
            await Expect("RecallArchiveDirectoryEntry", Patch(standard, (int)offset + 28, 200, 2));
            await Expect("RecallArchiveDirectoryEntry", Patch(standard, (int)offset + 30, 2000, 2));
            await Expect("RecallArchiveDirectoryEntry", Patch(standard, (int)offset + 32, 2000, 2));
            await Expect("RecallArchiveDirectoryEntry", Patch(standard, eocd + 12, 50, 4));

            await Expect("RecallArchiveEntries", Standard(("manifest.json", manifest), ("other.bin", events)));
            await Expect("RecallArchiveEntries", Standard(("manifest.json", manifest), ("manifest.json", manifest)));
            await Expect("RecallManifestLimit", Standard(("manifest.json", new byte[RecallStore.ManifestLimit + 1]), ("events.bin", events)));
            await Expect("RecallManifestInvalid", Standard(("manifest.json", "null"u8.ToArray()), ("events.bin", events)));
            await Expect("RecallImportBudgetOrState", Standard(("manifest.json", Manifest(m => m with { State = "Interrupted" })), ("events.bin", events)));
            await Expect("RecallImportBudgetOrState", Standard(("manifest.json", manifest), ("events.bin", events[..^1])));
            await Expect("RecallImportBudgetOrState", standard, 2);
            await Expect("RecallJournalCountersMismatch", Standard(("manifest.json", Manifest(m => m with { StoredBytes = 71, EventCount = 0, ReceivedBytes = 71, DurableBytes = 0, GapCount = 0 })), ("events.bin", events)));
            await Expect("RecallJournalCountersMismatch", Standard(("manifest.json", Manifest(m => m with { GapCount = 1 })), ("events.bin", events)));

            // A deflated journal entry that holds one byte less than both its header and the manifest declare ends early.
            byte[] shortened;
            using (var buffer = new MemoryStream())
            {
                using (var archive = new ZipArchive(buffer, ZipArchiveMode.Create, true))
                    foreach (var (name, content) in new[] { ("manifest.json", Manifest(m => m with { StoredBytes = m.StoredBytes + 1, ReceivedBytes = m.ReceivedBytes + 1, JournalLength = m.JournalLength + 1 })), ("events.bin", events) })
                        using (var stream = archive.CreateEntry(name, CompressionLevel.Optimal).Open()) stream.Write(content);
                shortened = buffer.ToArray();
            }
            byte[] eventsName = Encoding.ASCII.GetBytes("events.bin");
            for (int at = 0; at + 46 + eventsName.Length <= shortened.Length; at++)
            {
                uint signature = BinaryPrimitives.ReadUInt32LittleEndian(shortened.AsSpan(at));
                if (signature == 0x04034b50 && shortened.AsSpan(at + 30, eventsName.Length).SequenceEqual(eventsName)) shortened = Patch(shortened, at + 22, (ulong)events.Length + 1, 4);
                if (signature == 0x02014b50 && shortened.AsSpan(at + 46, eventsName.Length).SequenceEqual(eventsName)) shortened = Patch(shortened, at + 24, (ulong)events.Length + 1, 4);
            }
            await Expect("RecallEntryLength", shortened);

            Require(await Import(standard) == "", "A valid standard ZIP was refused");
            await Expect("RecallDestinationExists", standard);

            // A gap inside the journal lets a manifest claim fewer received bytes than the journal observed.
            await using var gapped = await RecallStore.CreateAsync(root, null, settings);
            await gapped.AppendEventAsync(new RecallEvent(1, "stdout", 0, 0, [1]));
            await gapped.AppendEventAsync(new RecallEvent(2, "stdout", 1, 5, [2]));
            RecallCapture holed = await gapped.CompleteAsync(true, new("Success", 0, "Executed"), 6);
            string holedZip = Path.Combine(root, "holed.zip");
            await RecallArchive.ExportAsync(holed, holedZip, true, 0);
            byte[] holedManifest, holedEvents;
            using (var source = ZipFile.OpenRead(holedZip))
            {
                holedManifest = Read(source.GetEntry("manifest.json")!);
                holedEvents = Read(source.GetEntry("events.bin")!);
            }
            var claimed = JsonSerializer.Deserialize<RecallJournalMetadata>(holedManifest, RecallStore.JsonOptions)! with { ReceivedBytes = 2, GapCount = 1 };
            await Expect("RecallJournalCountersMismatch", Standard(("manifest.json", JsonSerializer.SerializeToUtf8Bytes(claimed, RecallStore.JsonOptions)), ("events.bin", holedEvents)));
        });
    }

    /// <summary>Reads a whole small entry.</summary>
    private static byte[] Read(ZipArchiveEntry entry)
    {
        using var stream = entry.Open();
        using var copy = new MemoryStream();
        stream.CopyTo(copy);
        return copy.ToArray();
    }

    /// <summary>Asserts an independent expected property.</summary>
    private static void Require(bool condition, string reason) { if (!condition) throw new InvalidOperationException(reason); }
}
