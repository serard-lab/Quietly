using Quietly;
using System.IO.Compression;
using System.Text.Json;

/// <summary>Independent durable-storage, corruption, recovery and ZIP64 properties.</summary>
internal static class RecallDurableCases
{
    /// <summary>Registers bounded deterministic cases with the existing companion runner.</summary>
    /// <param name="test">Independent test registrar.</param>
    /// <param name="settings">Known byte-only settings.</param>
    public static async Task RunAsync(Func<string, Func<Task>, Task> test, RecallAnalysisSettings settings)
    {
        await test("Recall durable directory keeps identity names and exact mixed bytes", async () =>
        {
            string root = Root();
            await using var writer = await RecallStore.CreateAsync(root, "développement", settings);
            await writer.AppendAsync("stdout", [0, 255, 195, 169]); await writer.AppendAsync("stderr", [7, 8]);
            await writer.CheckpointAsync();
            var live = await RecallStore.OpenAsync(root, writer.RecallId);
            Require(live.State == "Recording" && !live.Recovered && !live.SourceComplete && live.Events.Sum(e => (long)e.ByteCount) == 6, "live checkpoint prefix");
            var capture = await writer.CompleteAsync(true, new("Success", 0, "Executed"));
            Require(capture.IsSaved && capture.CaptureId == capture.RecallId && capture.RecallName == "développement" && capture.DurableBytes == 6, "identity or durability");
            Require(capture.Events.SelectMany(e => e.Bytes).SequenceEqual(new byte[] { 0, 255, 195, 169, 7, 8 }), "byte identity");
            Require(capture.Events[1].Stream == "stderr" && capture.Events[1].Offset == 0 && capture.Events[1].ObservedOffset == 4, "mixed ordering");
            var rows = await RecallStore.ListAsync(root); Require(rows.Count == 1 && rows[0].RecallId == capture.RecallId, "catalog");
            var reopened = await RecallStore.OpenAsync(root, capture.RecallId); Require(reopened.EventCount == 2 && reopened.SourceComplete, "restart");
            await RejectAsync(() => RecallStore.OpenAsync(root, "../escape"));
            await RejectAsync(() => RecallStore.SaveDirectoryAsync(capture, capture.StoragePath!));
            await RejectAsync(() => RecallArchive.ImportAsync(capture.StoragePath!, 5, root));
            string wrongId = Guid.NewGuid().ToString("N"), wrongDirectory = Path.Combine(root, wrongId);
            Directory.CreateDirectory(wrongDirectory);
            File.Copy(Path.Combine(capture.StoragePath!, "manifest.json"), Path.Combine(wrongDirectory, "manifest.json"));
            File.Copy(Path.Combine(capture.StoragePath!, "events.bin"), Path.Combine(wrongDirectory, "events.bin"));
            await RejectAsync(() => RecallStore.OpenAsync(root, wrongId));
        });
        await test("Recall interrupted journals recover only complete records and reject corruption", async () =>
        {
            string root = Root(); var writer = await RecallStore.CreateAsync(root, "crash", settings);
            await writer.AppendAsync("stdout", [1, 2, 3]); await writer.AppendAsync("stderr", [4]);
            string id = writer.RecallId, path = writer.DirectoryPath;
            await writer.DisposeAsync();
            await using (var tail = new FileStream(Path.Combine(path, "events.bin"), FileMode.Append)) await tail.WriteAsync(new byte[] { 1, 2, 3 });
            var recovered = await RecallStore.OpenAsync(root, id);
            Require(recovered.Recovered && recovered.State == "Interrupted" && !recovered.SourceComplete && recovered.RetainedBytes == 4 && recovered.DurableBytes == 0, "recovery completeness");
            Require(recovered.Events.SelectMany(e => e.Bytes).SequenceEqual(new byte[] { 1, 2, 3, 4 }), "partial tail leaked");
            await using (var corrupt = new FileStream(Path.Combine(path, "events.bin"), FileMode.Open, FileAccess.Write)) { corrupt.Position = RecallJournalReader.PreambleLength + RecallJournalReader.HeaderLength; await corrupt.WriteAsync(new byte[] { 99 }); }
            await RejectAsync(() => RecallStore.OpenAsync(root, id));
        });
        await test("Recall interrupted journals discard zero-filled and torn tails but never corruption inside the checkpoint", async () =>
        {
            const int Header = RecallJournalReader.HeaderLength, Hash = RecallJournalReader.HashLength, Preamble = RecallJournalReader.PreambleLength;
            async Task<(string Root, string Id, string Path)> Interrupted(bool checkpointFirst)
            {
                string root = Root(); var writer = await RecallStore.CreateAsync(root, "tail", settings);
                await writer.AppendAsync("stdout", [1, 2, 3]);
                if (checkpointFirst) await writer.CheckpointAsync();
                await writer.AppendAsync("stderr", [4]);
                string id = writer.RecallId, path = writer.DirectoryPath; await writer.DisposeAsync();
                return (root, id, path);
            }
            async Task AppendAsync(string path, byte[] bytes) { await using var tail = new FileStream(Path.Combine(path, "events.bin"), FileMode.Append); await tail.WriteAsync(bytes); }
            async Task PatchAsync(string path, long position, byte value) { await using var file = new FileStream(Path.Combine(path, "events.bin"), FileMode.Open, FileAccess.Write); file.Position = position; await file.WriteAsync(new[] { value }); }
            static byte[] Bytes(RecallCapture capture) => capture.Events.SelectMany(e => e.Bytes).ToArray();
            long secondRecord = Preamble + Header + 3 + Hash;
            // A zero-filled suffix after the last record is crash residue: every complete record survives.
            var (root, id, path) = await Interrupted(false); await AppendAsync(path, new byte[4096]);
            var zeroed = await RecallStore.OpenAsync(root, id);
            Require(zeroed.Recovered && zeroed.State == "Interrupted" && zeroed.EventCount == 2 && Bytes(zeroed).SequenceEqual(new byte[] { 1, 2, 3, 4 }), "zero-filled tail lost valid records");
            // The same residue after a checkpoint keeps the checkpointed prefix and the later complete record.
            (root, id, path) = await Interrupted(true); await AppendAsync(path, new byte[Header - 1]);
            var checkpointed = await RecallStore.OpenAsync(root, id);
            Require(checkpointed.EventCount == 2 && checkpointed.DurableBytes == 3 && Bytes(checkpointed).SequenceEqual(new byte[] { 1, 2, 3, 4 }), "checkpoint prefix or short zero tail");
            // A torn last record (complete frame, damaged payload) is dropped; the earlier prefix stays.
            (root, id, path) = await Interrupted(false); await PatchAsync(path, secondRecord + Header, 99);
            var torn = await RecallStore.OpenAsync(root, id);
            Require(torn.EventCount == 1 && Bytes(torn).SequenceEqual(new byte[] { 1, 2, 3 }), "torn last record kept");
            // Non-zero garbage after a failing record is corruption, not residue.
            (root, id, path) = await Interrupted(false); await AppendAsync(path, Enumerable.Repeat((byte)0xAB, Header + 8).ToArray());
            await RejectAsync(() => RecallStore.OpenAsync(root, id));
            // A damaged record that is followed by another record is never discarded.
            (root, id, path) = await Interrupted(false); await PatchAsync(path, Preamble + Header, 99);
            await RejectAsync(() => RecallStore.OpenAsync(root, id));
            // Damage inside the checkpointed prefix is rejected even when the file also ends with zeros.
            (root, id, path) = await Interrupted(true); await PatchAsync(path, Preamble + Header, 99); await AppendAsync(path, new byte[4096]);
            await RejectAsync(() => RecallStore.OpenAsync(root, id));
            // A damaged final record is not torn residue when the checkpoint already covers it.
            (root, id, path) = await Interrupted(true); await PatchAsync(path, Preamble + Header, 99);
            await using (var cut = new FileStream(Path.Combine(path, "events.bin"), FileMode.Open, FileAccess.Write)) cut.SetLength(secondRecord);
            await RejectAsync(() => RecallStore.OpenAsync(root, id));
        });
        await test("Recall ZIP64 levels zero through nine interoperate and import lazily", async () =>
        {
            string root = Root(); var collector = new RecallCollector(new("All", "Head")); collector.Append("stdout", Enumerable.Repeat((byte)42, 65536).ToArray()); collector.Append("stderr", [1, 2]);
            var capture = collector.Snapshot(false, settings, new("Timeout", null, "Executed"));
            for (int level = 0; level <= 9; level++)
            {
                string zipPath = Path.Combine(root, "level-" + level + ".zip");
                var report = await RecallArchive.ExportAsync(capture, zipPath, true, level);
                Require(report.OutputBytes == new FileInfo(zipPath).Length && report.CompressionLevel == level && report.Ratio > 0, "transport measurements");
                if (level > 0) Require(report.OutputBytes < report.InputBytes, "compressible fixture not compressed");
                using (var zip = ZipFile.OpenRead(zipPath)) { Require(zip.Entries.Count == 2 && zip.GetEntry("events.bin")!.Length > 65536, "independent ZIP reader"); }
                var imported = await RecallArchive.ImportAsync(zipPath, null, Path.Combine(root, "imports-" + level));
                Require(imported.IsSaved && imported.RecallId == capture.RecallId && !imported.SourceComplete && imported.SourceStatus?.Outcome == "Timeout", "import metadata");
                Require(imported.Events.Sum(e => (long)e.ByteCount) == 65538, "streamed imported bytes");
                await RejectAsync(() => RecallArchive.ImportAsync(zipPath, 10, Path.Combine(root, "budget-" + level)));
            }
            await RejectAsync(() => RecallArchive.ExportAsync(capture, Path.Combine(root, "invalid.zip"), true, 10));
        });
        await test("Recall export and import publish atomically and leave no partial artifacts on failure", async () =>
        {
            string root = Root(); var collector = new RecallCollector(new("All", "Head")); collector.Append("stdout", Enumerable.Repeat((byte)0x5A, 64).ToArray());
            var capture = collector.Snapshot(false, settings, new("Success", 0, "Executed"));
            string zipPath = Path.Combine(root, "atomic.zip");
            await RecallArchive.ExportAsync(capture, zipPath, true, 0);
            Require(Directory.GetFiles(root, "*.partial").Length == 0, "export left a partial transport");
            await RejectAsync(() => RecallArchive.ExportAsync(capture, zipPath, true, 0));
            Require(Directory.GetFiles(root, "*.partial").Length == 0 && new FileInfo(zipPath).Length > 0, "failed export disturbed the destination or left a partial");
            // Stored entries keep the payload verbatim, so one flipped byte is an independent integrity violation.
            byte[] archive = await File.ReadAllBytesAsync(zipPath); int at = archive.AsSpan().IndexOf(Enumerable.Repeat((byte)0x5A, 64).ToArray());
            Require(at > 0, "stored payload not found"); archive[at + 10] ^= 1;
            string tampered = Path.Combine(root, "tampered.zip"); await File.WriteAllBytesAsync(tampered, archive);
            string imports = Path.Combine(root, "imports");
            await RejectAsync(() => RecallArchive.ImportAsync(tampered, null, imports));
            Require(!Directory.Exists(imports) || Directory.GetFileSystemEntries(imports).Length == 0, "failed import left a half-imported capture or staging directory");
            var imported = await RecallArchive.ImportAsync(zipPath, null, imports);
            Require(imported.IsSaved && Directory.GetFileSystemEntries(imports).Length == 1 && Directory.GetFiles(imports, "*", SearchOption.AllDirectories).All(f => !f.EndsWith(".tmp")), "successful import layout");
            if (!OperatingSystem.IsWindows())
            {
                var mode = File.GetUnixFileMode(Path.Combine(imported.StoragePath!, "events.bin")) | File.GetUnixFileMode(Path.Combine(imported.StoragePath!, "manifest.json"));
                Require((mode & (UnixFileMode.GroupRead | UnixFileMode.GroupWrite | UnixFileMode.OtherRead | UnixFileMode.OtherWrite | UnixFileMode.GroupExecute | UnixFileMode.OtherExecute)) == 0, "capture files are not owner-only");
            }
        });
        await test("Recall journal generated mixed streams preserve independent oracle seed 610611", async () =>
        {
            var random = new Random(610611);
            for (int trial = 0; trial < 40; trial++)
            {
                string root = Root(); await using var writer = await RecallStore.CreateAsync(root, "same name", settings);
                var expected = new List<byte>(); var expectedStreams = new List<string>();
                for (int i = 0; i < 25; i++)
                {
                    var bytes = new byte[random.Next(1, 300)]; random.NextBytes(bytes); string stream = random.Next(2) == 0 ? "stdout" : "stderr";
                    expected.AddRange(bytes); expectedStreams.Add(stream); await writer.AppendAsync(stream, bytes); Array.Fill(bytes, (byte)0);
                }
                var capture = await writer.CompleteAsync(true, new("Success", 0, "Executed"));
                Require(capture.Events.SelectMany(e => e.Bytes).SequenceEqual(expected), "generated bytes");
                Require(capture.Events.Select(e => e.Stream).SequenceEqual(expectedStreams), "generated stream order");
                Require(capture.Events.Select(e => e.Sequence).SequenceEqual(Enumerable.Range(1, 25).Select(i => (long)i)), "generated sequences");
            }
        });
        await test("Recall has no twenty-thousand-event or 32-bit stream offset ceiling", async () =>
        {
            string root = Root(); await using var writer = await RecallStore.CreateAsync(root, null, settings);
            for (int i = 0; i < 20001; i++) await writer.AppendAsync("stdout", [17]);
            var capture = await writer.CompleteAsync(true, new("Success", 0, "Executed"));
            Require(capture.EventCount == 20001 && capture.Events.Sum(e => (long)e.ByteCount) == 20001, "old event ceiling");
            long offset = (long)uint.MaxValue + 17;
            var large = new RecallCapture(Guid.NewGuid().ToString("N"), [new RecallEvent(1, "stdout", offset, offset, [99])], offset + 1, false, settings);
            var saved = await RecallStore.SaveDirectoryAsync(large, Path.Combine(root, "large-offset"));
            Require(saved.Events[0].Offset == offset && saved.ReceivedBytes == offset + 1 && saved.Gaps[0].ByteCount == offset, "64-bit offsets");
            var view = RecallReader.Read(saved, 1, "stdout", offset, 1, 0, 1, 1); Require(view.Count == 1 && view[0].Bytes[0] == 99, "bounded large-offset query");
        });
        await test("Recall manifest and archive fuzz reject malformed inert input seed 1906", async () =>
        {
            string root = Root(); await using var writer = await RecallStore.CreateAsync(root, null, settings); await writer.AppendAsync("stdout", [1]);
            var capture = await writer.CompleteAsync(true, new("Success", 0, "Executed")); string manifest = Path.Combine(capture.StoragePath!, "manifest.json");
            var valid = JsonSerializer.Deserialize<RecallJournalMetadata>(await File.ReadAllTextAsync(manifest))!;
            foreach (var invalid in new[] { valid with { Version = 99 }, valid with { Version = 3 }, valid with { Version = 3, ArgvString = "dotnet --version" }, valid with { ArgvString = " " }, valid with { StoredBytes = -1 }, valid with { EventCount = long.MaxValue }, valid with { JournalLength = 1 }, valid with { RecallId = "../outside" }, valid with { Settings = settings with { RecordDelimiter = "" } } })
            {
                await File.WriteAllBytesAsync(manifest, JsonSerializer.SerializeToUtf8Bytes(invalid));
                await RejectAsync(() => RecallStore.OpenDirectoryAsync(capture.StoragePath!));
            }
            await File.WriteAllBytesAsync(manifest, JsonSerializer.SerializeToUtf8Bytes(valid));
            string malformed = Path.Combine(root, "malformed.zip"); var random = new Random(1906);
            for (int i = 0; i < 100; i++) { byte[] bytes = new byte[random.Next(1, 1024)]; random.NextBytes(bytes); await File.WriteAllBytesAsync(malformed, bytes); await RejectAsync(() => RecallArchive.ImportAsync(malformed, 1024, root)); }
            string traversal = Path.Combine(root, "traversal.zip"); using (var zip = ZipFile.Open(traversal, ZipArchiveMode.Create)) { zip.CreateEntry("../manifest.json"); zip.CreateEntry("events.bin"); }
            await RejectAsync(() => RecallArchive.ImportAsync(traversal, null, root));
        });
        await test("Recall manifest version 5 alone carries a record byte, and a capture without one mentions none", async () =>
        {
            var framed = settings with { RecordDelimiter = null, RecordByte = 0 };
            foreach (string? argv in new[] { null, "tool --flag" })
            {
                string root = Root(); await using var writer = await RecallStore.CreateAsync(root, null, framed, argv); await writer.AppendAsync("stdout", [1, 0]);
                var capture = await writer.CompleteAsync(true, new("Success", 0, "Executed")); string manifest = Path.Combine(capture.StoragePath!, "manifest.json");
                using (var document = JsonDocument.Parse(await File.ReadAllBytesAsync(manifest)))
                    Require(document.RootElement.GetProperty("Version").GetInt32() == 5 && document.RootElement.GetProperty("Settings").GetProperty("RecordByte").GetInt32() == 0, "A record byte was saved outside version 5");
                var reopened = await RecallStore.OpenDirectoryAsync(capture.StoragePath!);
                Require(reopened.Settings == framed && reopened.ArgvString == argv, "A version-5 capture changed when reopened");
                var valid = JsonSerializer.Deserialize<RecallJournalMetadata>(await File.ReadAllTextAsync(manifest))!;
                foreach (var invalid in new[] { valid with { Version = 2, ArgvString = null }, valid with { Version = 3, ArgvString = "tool" }, valid with { Version = 4 }, valid with { ArgvString = " " }, valid with { Settings = framed with { RecordByte = 256 } }, valid with { Settings = framed with { RecordByte = -1 } }, valid with { Settings = framed with { RecordDelimiter = "\n" } } })
                {
                    await File.WriteAllBytesAsync(manifest, JsonSerializer.SerializeToUtf8Bytes(invalid));
                    await RejectAsync(() => RecallStore.OpenDirectoryAsync(capture.StoragePath!));
                }
                foreach (int edge in new[] { 0, 255 })
                {
                    await File.WriteAllBytesAsync(manifest, JsonSerializer.SerializeToUtf8Bytes(valid with { Settings = framed with { RecordByte = edge } }));
                    Require((await RecallStore.OpenDirectoryAsync(capture.StoragePath!)).Settings.RecordByte == edge, "A record byte at the edge of its range was refused");
                }
            }
            // Without a record byte the key is absent, not null, so the same manifest under version 4 is still valid.
            foreach (string? argv in new[] { null, "tool --flag" })
            {
                string root = Root(); await using var writer = await RecallStore.CreateAsync(root, null, settings with { RecordDelimiter = "\n" }, argv); await writer.AppendAsync("stdout", [1]);
                var capture = await writer.CompleteAsync(true, new("Success", 0, "Executed"));
                string manifest = Path.Combine(capture.StoragePath!, "manifest.json"), text = await File.ReadAllTextAsync(manifest);
                using var document = JsonDocument.Parse(text);
                Require(document.RootElement.GetProperty("Version").GetInt32() == 5 && !document.RootElement.GetProperty("Settings").TryGetProperty("RecordByte", out _), "An ordinary manifest changed its version or gained a key");
                await File.WriteAllTextAsync(manifest, text.Replace("\"Version\":5,", "\"Version\":4,"));
                Require((await RecallStore.OpenDirectoryAsync(capture.StoragePath!)).ArgvString == argv, "A version-4 manifest was refused");
            }
        });

        await test("Recall keeps argv in memory, on disk and through ZIP, and a capture without a command has none", async () =>
        {
            string root = Root();
            const string argv = "dotnet 'é漢🙂 a''b' ''";
            var collector = new RecallCollector(new("All", "Head"));
            collector.Append("stdout", [42]);
            RecallCapture memory = collector.Snapshot(true, settings, argvString: argv);
            Require(memory.ArgvString == argv, "Memory command changed");
            string directory = Path.Combine(root, "saved");
            var saved = await RecallStore.SaveDirectoryAsync(memory, directory);
            Require(saved.JournalMetadata!.Version == 5 && saved.ArgvString == argv, "Disk command changed");
            Require((await RecallStore.OpenDirectoryAsync(directory)).ArgvString == argv, "Reopened command missing");
            string zip = Path.Combine(root, "saved.zip");
            await RecallArchive.ExportAsync(saved, zip, zip: true);
            var imported = await RecallArchive.ImportAsync(zip, null, Path.Combine(root, "import"));
            Require(imported.ArgvString == argv && imported.Events.Single().Bytes.SequenceEqual(new byte[] { 42 }), "ZIP command or payload changed");

            string silent = Path.Combine(root, "silent");
            await using var writer = await RecallJournalWriter.CreateAsync(silent, Guid.NewGuid().ToString("N"), null, settings);
            await writer.CompleteAsync(true, null);
            Require((await RecallStore.OpenDirectoryAsync(silent)).ArgvString is null, "A command was fabricated");
        });

        await test("Recall manifests of versions 2, 3 and 4 stay readable, later versions keep each encoding, and no version reads the names of another", async () =>
        {
            string root = Root();
            const string id = "0123456789abcdef0123456789abcdef";
            // One byte 42 on stdout, journaled by the engine: only the manifest has an earlier shape.
            string source = Path.Combine(root, "source");
            await using (var writer = await RecallJournalWriter.CreateAsync(source, id, null, settings)) { await writer.AppendAsync("stdout", [42]); await writer.CompleteAsync(true, new("Success", 0, "Executed")); }
            byte[] events = await File.ReadAllBytesAsync(Path.Combine(source, "events.bin"));
            // Written literally, as earlier releases stored it.
            string Stored(string version, string command, string modes) => "{\"Version\":" + version + "," + command + "\"RecallId\":\"" + id + "\",\"RecallName\":null,\"CreatedUtc\":\"2026-01-01T00:00:00+00:00\",\"UpdatedUtc\":\"2026-01-01T00:00:01+00:00\",\"State\":\"Completed\",\"Settings\":{"
                + modes + ",\"RecordDelimiter\":\"\\n\",\"MaxRecordBytes\":64},\"SourceStatus\":{\"Outcome\":\"Success\",\"ExitCode\":0,\"EffectStatus\":\"Executed\"},\"SourceComplete\":true,\"ReceivedBytes\":1,\"StoredBytes\":1,\"DurableBytes\":1,\"EventCount\":1,\"GapCount\":0,\"JournalLength\":"
                + events.Length + ",\"ParentCaptureId\":null,\"Transformation\":null}";
            async Task<string> Directory(string manifest)
            {
                string directory = Path.Combine(root, Guid.NewGuid().ToString("N"));
                System.IO.Directory.CreateDirectory(directory);
                await File.WriteAllTextAsync(Path.Combine(directory, "manifest.json"), manifest);
                await File.WriteAllBytesAsync(Path.Combine(directory, "events.bin"), events);
                return directory;
            }
            const string argv = "\"ArgvString\":\"tool --flag\",", mixedModes = "\"StdoutMode\":\"Text\",\"StderrMode\":\"Bytes\"", encodings = "\"StdOutEncoding\":\"Utf16\",\"StdErrEncoding\":\"Utf8\"";
            foreach (var (version, command, names, stdout, stderr) in new[] { ("2", "", mixedModes, "Utf8", "Bytes"), ("3", argv, mixedModes, "Utf8", "Bytes"), ("4", "", encodings, "Utf16", "Utf8"), ("4", argv, encodings, "Utf16", "Utf8"), ("5", argv, encodings, "Utf16", "Utf8") })
            {
                string stored = await Directory(Stored(version, command, names)), where = "Version " + version + ": ";
                RecallCapture opened = await RecallStore.OpenDirectoryAsync(stored);
                string zip = Path.Combine(root, Guid.NewGuid().ToString("N") + ".zip"), import = Path.Combine(root, Guid.NewGuid().ToString("N"));
                await RecallArchive.ExportAsync(opened, zip, zip: true);
                foreach (RecallCapture capture in new[] { opened, await RecallArchive.ImportAsync(zip, null, import), await RecallStore.SaveDirectoryAsync(opened, Path.Combine(root, Guid.NewGuid().ToString("N"))) })
                {
                    Require(capture.Settings == new RecallAnalysisSettings(stdout, stderr, "\n", 64), where + capture.Settings);
                    Require(capture.ArgvString == (command == "" ? null : "tool --flag") && capture.SourceComplete && capture.Events.Single().Bytes.SequenceEqual(new byte[] { 42 }), where + "the command, the status or the payload changed");
                }
                string rewritten = await File.ReadAllTextAsync(Path.Combine(import, id, "manifest.json"));
                Require(rewritten.StartsWith("{\"Version\":5,", StringComparison.Ordinal) && rewritten.Contains("\"StdOutEncoding\":\"" + stdout + "\"", StringComparison.Ordinal) && !rewritten.Contains("Mode", StringComparison.Ordinal), where + "an import kept the former names: " + rewritten);
            }
            foreach (string manifest in new[]
            {
                Stored("1", "", mixedModes), Stored("6", "", encodings), Stored("2", argv, mixedModes), Stored("3", "", mixedModes), Stored("4", "", mixedModes), Stored("2", "", encodings), Stored("3", argv, encodings),
                Stored("2", "", mixedModes.Replace("Text", "Utf8")), Stored("2", "", "\"StdoutMode\":\"Text\""), Stored("4", "", "\"StdOutEncoding\":\"Utf8\""), Stored("4", "", encodings.Replace("Utf16", "utf16")),
                Stored("2", "", mixedModes + ",\"StdOutEncoding\":\"Utf8\""), Stored("4", "", encodings).Replace("\"Version\":4,", ""),
            })
            {
                string directory = await Directory(manifest);
                await RejectAsync(() => RecallStore.OpenDirectoryAsync(directory));
            }
            // An unknown stored mode, a version 2 with the command, a version 3 without it.
            foreach (string manifest in new[] { Stored("2", "", mixedModes.Replace("Text", "Utf8")), Stored("2", argv, mixedModes), Stored("3", "", mixedModes) })
            {
                string directory = await Directory(manifest), message = "";
                try { await RecallStore.OpenDirectoryAsync(directory); }
                catch (InvalidDataException error) { message = error.Message; }
                Require(message == "RecallManifestInvalid", "Refused with '" + message + "': " + manifest);
            }
            bool refused = false;
            try { JsonSerializer.Serialize(settings, new JsonSerializerOptions { Converters = { new RecallModeSettingsConverter() } }); }
            catch (NotSupportedException) { refused = true; }
            Require(refused, "The former names were written");
        });

        await test("Recall rejects oversized argv before creating a journal", async () =>
        {
            string directory = Path.Combine(Root(), "too-large");
            await RejectAsync(() => RecallJournalWriter.CreateAsync(directory, Guid.NewGuid().ToString("N"), null, settings, new string('漢', RecallStore.ManifestLimit / 6)));
            Require(!Directory.Exists(directory), "Oversized manifest left a journal");
        });
    }

    /// <summary>Creates a case-owned report directory, retaining all failing evidence.</summary>
    private static string Root()
    {
        string root = Environment.GetEnvironmentVariable("QUIETLY_RECALL_TEST_ROOT") ?? throw new InvalidOperationException("RecallTestRootRequired");
        string directory = Path.Combine(root, Guid.NewGuid().ToString("N")); Directory.CreateDirectory(directory); return directory;
    }
    /// <summary>Asserts an independent expected property.</summary>
    private static void Require(bool condition, string reason) { if (!condition) throw new InvalidOperationException(reason); }
    /// <summary>Requires validation or integrity rejection; does not treat assertion failures as success.</summary>
    private static async Task RejectAsync(Func<Task> operation)
    {
        bool rejected = false;
        try { await operation(); } catch (Exception e) when (e is IOException or InvalidDataException or ArgumentException or OverflowException or JsonException) { rejected = true; }
        Require(rejected, "malformed evidence accepted");
    }
}
