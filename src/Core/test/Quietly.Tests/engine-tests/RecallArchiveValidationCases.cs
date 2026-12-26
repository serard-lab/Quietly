using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using Quietly;

/// <summary>Each refusal of a ZIP import, from a byte-patched copy of a real export or a rebuilt standard ZIP.</summary>
internal static class RecallArchiveValidationCases
{
    /// <summary>Registers the cases; they need QUIETLY_RECALL_TEST_ROOT.</summary>
    /// <param name="test">Existing companion assertion runner.</param>
    /// <param name="settings">Inert analysis settings of the written captures.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> test, RecallAnalysisSettings settings)
    {
        await test("Recall ZIP import refuses each malformed directory, entry set, manifest, state and counter", async () =>
        {
            string root = Environment.GetEnvironmentVariable("QUIETLY_RECALL_TEST_ROOT") ?? throw new InvalidOperationException("RecallTestRootRequired");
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
            async Task<string> Import(byte[] bytes, long? maximum = null, string? into = null)
            {
                string path = Path.Combine(root, "case-" + ++number + ".zip");
                File.WriteAllBytes(path, bytes);
                try { await RecallArchive.ImportAsync(path, maximum, into ?? imports); return ""; }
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
            async Task Expect(string code, byte[] bytes, long? maximum = null, string? into = null)
            {
                string observed = await Import(bytes, maximum, into);
                Require(observed == code, "Expected " + code + ", observed '" + observed + "'");
            }

            string refused = "";
            try { await RecallArchive.ImportAsync(exported, 0, imports); } catch (ArgumentOutOfRangeException error) { refused = error.ParamName ?? ""; }
            Require(refused == "maximumBytes", "A zero budget was accepted");
            try { await RecallArchive.ImportAsync(capture.StoragePath!, 2, imports); refused = ""; } catch (InvalidDataException error) { refused = error.Message; }
            Require(refused == "RecallImportBudget", "A directory over budget was opened: " + refused);
            Require((await RecallArchive.ImportAsync(capture.StoragePath!, 3, imports)).RetainedBytes == 3, "A directory exactly at its budget was refused");

            await Expect("RecallArchiveMultiDisk", Patch(zip64, end + 4, 1, 4));
            await Expect("RecallArchiveDirectoryMissing", Patch(zip64, end, 0, 4));
            await Expect("RecallZip64Locator", Patch(zip64, locator, 0, 4));
            await Expect("RecallZip64Offset", Patch(zip64, locator + 8, (ulong)zip64.Length, 8));
            await Expect("RecallZip64Header", Patch(zip64, record, 0, 4));
            await Expect("RecallZip64Header", Patch(zip64, record + 4, 45, 8));
            await Expect("RecallZip64Header", Patch(zip64, record + 16, 1, 8));
            await Expect("RecallZip64Entries", Patch(zip64, record + 24, 3, 8));
            // A ZIP64 record cannot end where the file ends, since its locator and end record follow it.
            await Expect("RecallZip64Header", Patch(zip64, locator + 8, (ulong)zip64.Length - 56, 8));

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
            await Expect("RecallImportBudgetOrState", standard, 1);
            await Expect("RecallManifestInvalid", Standard(("manifest.json", Manifest(m => m with { GapCount = m.EventCount + 2 })), ("events.bin", events)));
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

            // From here an archive that passes every directory, entry and manifest check reaches the destination check.
            ulong realEntries = BinaryPrimitives.ReadUInt64LittleEndian(zip64.AsSpan(record + 32)), realSize = BinaryPrimitives.ReadUInt64LittleEndian(zip64.AsSpan(record + 40));
            await Expect("RecallDestinationExists", zip64);
            // Any one ZIP64 marker in the end record selects the ZIP64 record.
            ulong realOffset = BinaryPrimitives.ReadUInt64LittleEndian(zip64.AsSpan(record + 48));
            byte[] Markers(ulong entries, ulong size, ulong offset) => Patch(Patch(Patch(Patch(zip64, end + 8, entries, 2), end + 10, entries, 2), end + 12, size, 4), end + 16, offset, 4);
            await Expect("RecallDestinationExists", Markers(realEntries, realSize, uint.MaxValue));
            await Expect("RecallDestinationExists", Markers(realEntries, uint.MaxValue, realOffset));
            await Expect("RecallDestinationExists", Markers(ushort.MaxValue, realSize, realOffset));
            // A manifest of exactly the limit is read.
            byte[] padded = [.. manifest, .. Enumerable.Repeat((byte)' ', RecallStore.ManifestLimit - manifest.Length)];
            await Expect("RecallDestinationExists", Standard(("manifest.json", padded), ("events.bin", events)));
            // A longest archive comment puts the end record twenty bytes into the scanned suffix, right after its locator.
            byte[] commented64 = [.. Patch(zip64, end + 20, 65515, 2), .. Enumerable.Repeat((byte)' ', 65515)];
            await Expect("RecallDestinationExists", commented64);
            await Expect("RecallArchiveDirectoryLength", Patch(commented64, record + 40, 8192, 8));
            await Expect("RecallArchiveDirectoryLength", Patch(Patch(standard, eocd + 16, (ulong)standard.Length, 4), eocd + 12, 0, 4));
            await Expect("RecallArchiveDirectoryLength", Patch(standard, eocd + 12, (ulong)standard.Length - offset, 4));
            await Expect("RecallArchiveDirectoryEntry", Patch(standard, eocd + 12, 46, 4));
            byte[] empty;
            using (var buffer = new MemoryStream())
            {
                using (new ZipArchive(buffer, ZipArchiveMode.Create, true)) { }
                empty = buffer.ToArray();
            }
            Require(empty.Length == 22, "An empty ZIP is not a bare end record: " + empty.Length);
            await Expect("RecallArchiveDirectoryBudget", empty);
            // Archive and entry comments, one of the longest allowed size, and the longest extra field are skipped exactly.
            byte[] commented;
            using (var buffer = new MemoryStream())
            {
                using (var archive = new ZipArchive(buffer, ZipArchiveMode.Create, true))
                {
                    archive.Comment = "archive";
                    foreach (var (name, content, comment) in new[] { ("manifest.json", manifest, new string('c', 1024)), ("events.bin", events, "last") })
                    {
                        var entry = archive.CreateEntry(name, CompressionLevel.NoCompression);
                        entry.Comment = comment;
                        using var stream = entry.Open();
                        stream.Write(content);
                    }
                }
                commented = buffer.ToArray();
            }
            await Expect("RecallDestinationExists", commented);
            int commentedEnd = commented.Length - 22 - "archive".Length;
            uint commentedSize = BinaryPrimitives.ReadUInt32LittleEndian(commented.AsSpan(commentedEnd + 12));
            await Expect("RecallArchiveDirectoryEntry", Patch(commented, commentedEnd + 12, commentedSize - 1, 4));
            await Expect("RecallDestinationExists", WithExtra(standard, 1024));
            await Expect("RecallArchiveEntries", Standard((new string('a', 128), manifest), ("events.bin", events)));

            // A journal ending in fewer bytes than a record header is truncated, not a recoverable tail, in an import.
            byte[] tailed = [.. events, .. new byte[30]];
            await Expect("RecallJournalTruncated", Standard(("manifest.json", Manifest(m => m with { StoredBytes = m.StoredBytes + 30, ReceivedBytes = m.ReceivedBytes + 30, JournalLength = m.JournalLength + 30 })), ("events.bin", tailed)), into: Path.Combine(root, "tailed"));

            // A trailing gap counts once in the manifest beyond the gaps of the journal.
            await using (var trailing = await RecallStore.CreateAsync(root, null, settings))
            {
                await trailing.AppendAsync("stdout", [1]);
                RecallCapture open = await trailing.CompleteAsync(true, new("Success", 0, "Executed"), 4);
                string trailingZip = Path.Combine(root, "trailing.zip");
                await RecallArchive.ExportAsync(open, trailingZip, true, 0);
                RecallCapture imported = await RecallArchive.ImportAsync(trailingZip, null, Path.Combine(root, "trailing"));
                Require(imported.ReceivedBytes == 4 && imported.Gaps.Count == 1, "A trailing gap did not survive an import");
            }

            // A file link in place of the archive is refused before it is opened, although its target is a valid archive.
            string link = Path.Combine(root, "linked.zip");
            File.CreateSymbolicLink(link, exported);
            refused = "";
            try { await RecallArchive.ImportAsync(link, null, Path.Combine(root, "linked")); } catch (InvalidDataException error) { refused = error.Message; }
            Require(refused == "RecallStorageLinkRejected", "A file link was opened as an archive: " + refused);
            // The run directory is published as evidence, which refuses links: the link goes once its refusal is proven.
            File.Delete(link);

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

        await test("Recall export checks its level, reports exact directory bytes, zips a completed directory in place and copies any other capture privately", async () =>
        {
            string root = Environment.GetEnvironmentVariable("QUIETLY_RECALL_TEST_ROOT") ?? throw new InvalidOperationException("RecallTestRootRequired");
            root = Path.Combine(root, Guid.NewGuid().ToString("N"));
            string temporary = Path.Combine(root, "temporary");
            Directory.CreateDirectory(temporary);
            await using var writer = await RecallStore.CreateAsync(root, null, settings);
            await writer.AppendAsync("stdout", [1, 2, 3]);
            RecallCapture completed = await writer.CompleteAsync(true, new("Success", 0, "Executed"));

            string refusedDirectory = Path.Combine(root, "refused");
            string parameter = "";
            try { await RecallArchive.ExportAsync(completed, refusedDirectory, false, 10, temporary); } catch (ArgumentOutOfRangeException error) { parameter = error.ParamName ?? ""; }
            Require(parameter == "compression" && !Directory.Exists(refusedDirectory), "A directory export accepted level 10");
            string directory = Path.Combine(root, "directory");
            RecallTransportResult copied = await RecallArchive.ExportAsync(completed, directory, false, 6, temporary);
            long bytes = new FileInfo(Path.Combine(directory, "manifest.json")).Length + new FileInfo(Path.Combine(directory, "events.bin")).Length;
            Require(copied.InputBytes == bytes && copied.OutputBytes == bytes && copied.CompressionLevel == 0, "A directory export misreported its bytes: " + copied);

            // A file in place of the temporary root makes any private copy fail, so only the in-place route can succeed.
            string blocked = Path.Combine(root, "blocked");
            File.WriteAllText(blocked, "x");
            Require(File.Exists((await RecallArchive.ExportAsync(completed, Path.Combine(root, "in-place.zip"), true, 0, blocked)).Path), "A completed directory was copied before zipping");

            var memory = new RecallCapture(Guid.NewGuid().ToString("N"), [new RecallEvent(1, "stdout", 0, 0, [7, 8])], 2, true, settings);
            await RecallArchive.ExportAsync(memory, Path.Combine(root, "memory.zip"), true, 0, temporary);
            Require(Directory.GetFileSystemEntries(temporary).Length == 0, "A memory export left its private copy");

            var live = await RecallStore.CreateAsync(root, null, settings);
            await live.AppendAsync("stdout", [5, 6]);
            await live.CheckpointAsync();
            await live.DisposeAsync();
            File.Delete(Path.Combine(live.DirectoryPath, "writer.lock"));
            RecallCapture interrupted = await RecallStore.OpenDirectoryAsync(live.DirectoryPath);
            string interruptedZip = Path.Combine(root, "interrupted.zip");
            await RecallArchive.ExportAsync(interrupted, interruptedZip, true, 0, temporary);
            Require(Directory.GetFileSystemEntries(temporary).Length == 0, "An interrupted export left its private copy");
            RecallCapture imported = await RecallArchive.ImportAsync(interruptedZip, null, Path.Combine(root, "imports"));
            Require(interrupted.State == "Interrupted" && imported.State == "Completed" && imported.RetainedBytes == 2, "An interrupted capture was zipped in place: " + imported.State);
        });
    }

    /// <summary>Gives the first central directory entry of a small ZIP one extra field of an exact total length.</summary>
    /// <param name="zip">ZIP without an archive comment whose first entry has no extra field.</param>
    /// <param name="length">Total extra length, header included.</param>
    private static byte[] WithExtra(byte[] zip, int length)
    {
        int end = zip.Length - 22;
        int directory = (int)BinaryPrimitives.ReadUInt32LittleEndian(zip.AsSpan(end + 16));
        int name = BinaryPrimitives.ReadUInt16LittleEndian(zip.AsSpan(directory + 28));
        Require(BinaryPrimitives.ReadUInt16LittleEndian(zip.AsSpan(directory + 30)) == 0, "The first entry already has an extra field");
        byte[] extra = new byte[length];
        BinaryPrimitives.WriteUInt16LittleEndian(extra, 0xCAFE);
        BinaryPrimitives.WriteUInt16LittleEndian(extra.AsSpan(2), (ushort)(length - 4));
        int at = directory + 46 + name;
        byte[] result = [.. zip.AsSpan(0, at), .. extra, .. zip.AsSpan(at)];
        BinaryPrimitives.WriteUInt16LittleEndian(result.AsSpan(directory + 30), (ushort)length);
        int moved = end + length;
        BinaryPrimitives.WriteUInt32LittleEndian(result.AsSpan(moved + 12), BinaryPrimitives.ReadUInt32LittleEndian(result.AsSpan(moved + 12)) + (uint)length);
        return result;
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
