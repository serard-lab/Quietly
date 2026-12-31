using System.Collections;
using System.Text;
using System.Text.Json;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Captures of redacted output: what the manifest says of them, what carries it, and what a redacted call retains.</summary>
internal static class RecallRedactionCases
{
    /// <summary>Registers the cases with the existing companion runner.</summary>
    /// <param name="test">Independent test registrar.</param>
    /// <param name="settings">Known byte-only settings.</param>
    public static async Task RunAsync(Func<string, Func<Task>, Task> test, RecallAnalysisSettings settings)
    {
        await test("Recall manifest version 5 alone marks a redacted capture, whose markers and command line are written at its end", async () =>
        {
            foreach (var (created, completed, expected) in new (string?, string?, string?)[] { (null, null, null), (null, "tool [REDACTED:k]", "tool [REDACTED:k]"), ("tool --flag", null, "tool --flag"), ("tool abc", "tool [REDACTED:k]", "tool [REDACTED:k]") })
            {
                string root = Root(); await using var writer = await RecallStore.CreateAsync(root, null, settings, created, redacted: true); await writer.AppendAsync("stdout", [1]);
                string manifest = Path.Combine(writer.DirectoryPath, "manifest.json");
                // While it records, the manifest already says that the capture is redacted, and counts nothing yet.
                using (var recording = JsonDocument.Parse(await File.ReadAllBytesAsync(manifest)))
                    Require(recording.RootElement.GetProperty("Version").GetInt32() == 5 && recording.RootElement.GetProperty("Redacted").GetBoolean() && !recording.RootElement.TryGetProperty("Redactions", out _)
                        && (recording.RootElement.TryGetProperty("ArgvString", out JsonElement first) ? first.GetString() : null) == created, "The first manifest of a redacted capture");
                var capture = await writer.CompleteAsync(true, new("Success", 0, "Executed"), redactions: 3, argvString: completed);
                using (var document = JsonDocument.Parse(await File.ReadAllBytesAsync(manifest)))
                    Require(document.RootElement.GetProperty("Version").GetInt32() == 5 && document.RootElement.GetProperty("Redacted").GetBoolean() && document.RootElement.GetProperty("Redactions").GetInt64() == 3
                        && !document.RootElement.GetProperty("Settings").TryGetProperty("RecordByte", out _), "The last manifest of a redacted capture");
                Require(capture.Redacted && capture.Redactions == 3 && capture.ArgvString == expected, "A redacted capture when completed: " + capture.ArgvString);
                var reopened = await RecallStore.OpenDirectoryAsync(capture.StoragePath!);
                Require(reopened.Redacted && reopened.Redactions == 3 && reopened.ArgvString == expected && reopened.JournalMetadata!.Version == 5, "A redacted capture changed when reopened");

                var valid = JsonSerializer.Deserialize<RecallJournalMetadata>(await File.ReadAllTextAsync(manifest))!;
                foreach (var invalid in new[]
                {
                    // No earlier version marks a capture, and without the mark nothing counts markers.
                    valid with { Version = 4 }, valid with { Version = 4, Redactions = null }, valid with { ArgvString = " " }, valid with { Redacted = false }, valid with { Redactions = -1 },
                })
                {
                    await File.WriteAllBytesAsync(manifest, JsonSerializer.SerializeToUtf8Bytes(invalid));
                    await RejectAsync(() => RecallStore.OpenDirectoryAsync(capture.StoragePath!));
                }
                foreach (int version in new[] { 4, 5 })
                {
                    await File.WriteAllBytesAsync(manifest, JsonSerializer.SerializeToUtf8Bytes(valid with { Version = version, Redacted = false, Redactions = null }));
                    Require(!(await RecallStore.OpenDirectoryAsync(capture.StoragePath!)).Redacted, "A manifest without the mark was refused: " + version);
                }
                // A recording that was interrupted never counted its markers; a call can write none, or very many.
                foreach (long? count in new long?[] { null, 0, long.MaxValue })
                {
                    await File.WriteAllBytesAsync(manifest, JsonSerializer.SerializeToUtf8Bytes(valid with { Redactions = count }));
                    Require((await RecallStore.OpenDirectoryAsync(capture.StoragePath!)).Redactions == count, "A count of markers was refused: " + count);
                }
            }

            // A record byte and a redaction do not need each other.
            var framed = settings with { RecordByte = 0 };
            {
                string root = Root(); await using var both = await RecallStore.CreateAsync(root, null, framed, null, redacted: true);
                var capture = await both.CompleteAsync(true, null, redactions: 0);
                Require(capture.Redacted && capture.Redactions == 0 && capture.Settings.RecordByte == 0 && capture.JournalMetadata!.Version == 5, "A redacted capture of byte records");
                await using var raw = await RecallStore.CreateAsync(root, null, framed);
                var plain = await raw.CompleteAsync(true, null);
                string manifest = Path.Combine(plain.StoragePath!, "manifest.json");
                Require(!plain.Redacted && plain.Redactions is null, "A capture of raw byte records says it is redacted");
                // Raw output has no markers to count, whatever its version.
                await File.WriteAllBytesAsync(manifest, JsonSerializer.SerializeToUtf8Bytes(JsonSerializer.Deserialize<RecallJournalMetadata>(await File.ReadAllTextAsync(manifest))! with { Redactions = 0 }));
                await RejectAsync(() => RecallStore.OpenDirectoryAsync(plain.StoragePath!));
            }

            // The manifest of raw output has neither key: both are absent, not false or null.
            foreach (var (argv, kind) in new (string?, RecallAnalysisSettings)[] { (null, settings), ("tool --flag", settings), (null, framed) })
            {
                string root = Root(); await using var writer = await RecallStore.CreateAsync(root, null, kind, argv); await writer.AppendAsync("stdout", [1]);
                var capture = await writer.CompleteAsync(true, new("Success", 0, "Executed"));
                using var document = JsonDocument.Parse(await File.ReadAllBytesAsync(Path.Combine(capture.StoragePath!, "manifest.json")));
                Require(document.RootElement.GetProperty("Version").GetInt32() == 5 && !document.RootElement.TryGetProperty("Redacted", out _) && !document.RootElement.TryGetProperty("Redactions", out _),
                    "A manifest of raw output changed its version or gained a key: " + argv);
                Require(!capture.Redacted && capture.Redactions is null, "A capture of raw output says it is redacted");
            }

            // The markers of a redacted capture are counted at its end: their room is reserved before anything is recorded.
            var largest = new RecallJournalMetadata { Redacted = true, RecallId = "0123456789abcdef0123456789abcdef", CreatedUtc = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero) };
            RecallStore.EnsureManifestCapacity(largest with { ArgvString = new string('a', 62879) });
            bool limited = false;
            try { RecallStore.EnsureManifestCapacity(largest with { ArgvString = new string('a', 62880) }); } catch (InvalidDataException error) when (error.Message == "RecallManifestLimit") { limited = true; }
            Require(limited, "The largest count of markers was given no room");
        });

        await test("Recall carries a redaction through memory, a saved directory, a listing, a ZIP and a reduction, and raw output never gains one", async () =>
        {
            string root = Root();
            const string argv = "tool [REDACTED:k]";
            byte[] marker = "[REDACTED:k]"u8.ToArray();
            var collector = new RecallCollector(new("All", "Head"));
            collector.Append("stdout", marker); collector.Append("stderr", [7]);
            RecallCapture memory = collector.Snapshot(true, settings, argvString: argv, redacted: true, redactions: 1);
            Require(memory.Redacted && memory.Redactions == 1, "A redacted memory capture lost its flag or its count");

            var saved = await RecallStore.SaveDirectoryAsync(memory, Path.Combine(root, memory.RecallId));
            Require(saved.Redacted && saved.Redactions == 1 && saved.ArgvString == argv && saved.JournalMetadata!.Version == 5, "A saved redacted capture: " + saved.JournalMetadata!.Version);
            var raw = new RecallCollector(new("All", "Head")); raw.Append("stdout", [1]);
            RecallCapture native = raw.Snapshot(true, settings);
            var plain = await RecallStore.SaveDirectoryAsync(native, Path.Combine(root, native.RecallId));
            Require(!plain.Redacted && plain.Redactions is null && plain.JournalMetadata!.Version == 5, "A saved raw capture says it is redacted");
            var rows = await RecallStore.ListAsync(root);
            Require(rows.Count == 2 && rows.Single(row => row.RecallId == saved.RecallId).Redacted && !rows.Single(row => row.RecallId == plain.RecallId).Redacted, "The listing of a redacted and a raw capture");

            string zip = Path.Combine(root, "redacted.zip");
            await RecallArchive.ExportAsync(memory, zip, zip: true);
            var imported = await RecallArchive.ImportAsync(zip, null, Path.Combine(root, "import"));
            Require(imported.Redacted && imported.Redactions == 1 && imported.ArgvString == argv && imported.Events[0].Bytes.SequenceEqual(marker), "An imported redacted capture");
            var copy = await RecallStore.SaveDirectoryAsync(imported, Path.Combine(root, "copy"));
            Require(copy.Redacted && copy.Redactions == 1, "A copy of a saved redacted capture");

            // What is left of a redacted capture is redacted output still, and the count stays that of the call.
            var reduced = await RecallDevelopment.ReduceAsync(memory, candidate => candidate.Events.Any(item => item.Stream == "stderr"), 20, 5);
            Require(reduced.Capture.Redacted && reduced.Capture.Redactions == 1 && reduced.Capture.EventCount == 1 && reduced.Capture.ParentCaptureId == memory.CaptureId, "A reduced redacted capture");
            var kept = await RecallDevelopment.ReduceAsync(raw.Snapshot(true, settings), candidate => candidate.EventCount > 0, 20, 5);
            Require(!kept.Capture.Redacted && kept.Capture.Redactions is null, "A reduced raw capture says it is redacted");

            // Only redacted output counts markers, and never fewer than none.
            string id = Guid.NewGuid().ToString("N");
            var open = new RecallCapture(id, [], 0, true, settings, redacted: true);
            Require(open.Redacted && open.Redactions is null && new RecallCapture(id, [], 0, true, settings, redacted: true, redactions: 0).Redactions == 0, "A redacted capture without a count, or with none to count");
            RejectCode(() => new RecallCapture(id, [], 0, true, settings, redactions: 0));
            RejectCode(() => new RecallCapture(id, [], 0, true, settings, redacted: true, redactions: -1));
            RejectCode(() => collector.Snapshot(true, settings, redactions: 1));
        });

        await test("Recall of a redacted call retains what its analysis hands on, never a native block", async () =>
        {
            var lines = new RecallAnalysisSettings("Utf8", "Utf8", "\n", 64);
            EngineReply Block(string stream, string text) => new(new { Data = new { Completed = false, Stream = stream, Execution = (object?)null } }, Encoding.UTF8.GetBytes(text));
            // The value is cut by two blocks of stdout, and stderr speaks in between.
            var replies = new Queue<EngineReply>([Block("stdout", "one sec"), Block("stderr", "e secret\r\nf\n"), Block("stdout", "ret two\nsecret thr"), Block("stderr", "tail"), Block("stdout", "ee"),
                new EngineReply(new { Data = new { Completed = true, Execution = (object?)null } }, [])]);
            string root = Root();
            var writer = await RecallStore.CreateAsync(root, null, lines, null, redacted: true);
            var collected = new RecallCollector(new("All", "Head"), writer.RecallId);
            await using (writer)
            {
                var live = new QuietRuntime
                {
                    InvocationId = "i", Lifecycle = "Running", Exchange = (_, _) => replies.Dequeue(), Redaction = new RedactionScope(), RecallWriter = writer, RecallCollector = collected,
                    Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["RecordDelimiter"] = "LF", ["MaxRecordBytes"] = 64 },
                };
                live.Redact("secret", "s");
                Require(live.Redactions == 0 && !live.CaptureComplete, "A redacted call that read nothing yet: " + live.Redactions);
                while (!live.Completed) live.ReadEvent();
                live.CompleteStreams();
                Require(live.AnalysisComplete && live.Errors.Count == 0 && live.CaptureComplete && live.Redactions == 3, "The redacted call: " + live.Errors.Count + " " + live.Redactions);

                // The records of one block are one event of their stream, with the line endings the tool wrote; what no line ending closed comes at the end, stream by stream.
                string[] expected = ["stderr=e [REDACTED:s]\r\nf\n", "stdout=one [REDACTED:s] two\n", "stdout=[REDACTED:s] three", "stderr=tail"];
                RecallCapture memory = collected.Snapshot(live.CaptureComplete, lines, null, live.ArgvString, true, live.Redactions);
                RecallCapture disk = await writer.CompleteAsync(live.CaptureComplete, null, redactions: live.Redactions, argvString: live.ArgvString);
                foreach (RecallCapture capture in new[] { memory, disk })
                {
                    Require(capture.Events.Select(item => item.Stream + "=" + Encoding.UTF8.GetString(item.Bytes)).SequenceEqual(expected), "The events of a redacted capture: " + string.Join("|", capture.Events.Select(item => item.Stream + "=" + Encoding.UTF8.GetString(item.Bytes))));
                    Require(capture.Redacted && capture.Redactions == 3 && capture.SourceComplete && capture.CaptureComplete && capture.ReceivedBytes == expected.Sum(item => item.Length - 7), "The counts of a redacted capture: " + capture.ReceivedBytes);
                }
                Require(disk.JournalMetadata!.Version == 5 && disk.ArgvString is null, "The manifest of a redacted call without a command line");
                foreach (string file in new[] { "events.bin", "manifest.json" })
                    Require(File.ReadAllBytes(Path.Combine(disk.StoragePath!, file)).AsSpan().IndexOf("secret"u8) < 0, "A redacted value was written to " + file);
            }

            // A durable capture alone is kept the same way.
            var alone = await RecallStore.CreateAsync(root, null, lines, null, redacted: true);
            await using (alone)
            {
                var saving = new QuietRuntime { Redaction = new RedactionScope(), RecallWriter = alone, Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["RecordDelimiter"] = "LF", ["MaxRecordBytes"] = 64 } };
                saving.Redact("secret", "s");
                saving.StreamBlock("stdout", Encoding.UTF8.GetBytes("a secret\n"));
                saving.CompleteStreams();
                RecallCapture only = await alone.CompleteAsync(saving.CaptureComplete, null, redactions: saving.Redactions);
                Require(Encoding.UTF8.GetString(only.Events.Single().Bytes) == "a [REDACTED:s]\n" && only.Redactions == 1 && only.SourceComplete && !saving.RecallSaveFailed, "A durable capture alone: " + only.EventCount);
            }

            // A replay decodes the capture as the call did: each stream is kept in its own encoding.
            var wide = new RecallCollector(new("All", "Head"));
            var utf16 = new QuietRuntime { Redaction = new RedactionScope(), RecallCollector = wide, Request = new Hashtable { ["StdOutEncoding"] = "Utf16", ["StdErrEncoding"] = "Utf8", ["RecordDelimiter"] = "LF", ["MaxRecordBytes"] = 64 } };
            utf16.Redact("secret", "s");
            utf16.StreamBlock("stdout", Encoding.Unicode.GetBytes("é secret\r\n"));
            utf16.StreamBlock("stderr", Encoding.UTF8.GetBytes("é secret\n"));
            utf16.CompleteStreams();
            RecallCapture encoded = wide.Snapshot(utf16.CaptureComplete, lines with { StdOutEncoding = "Utf16" }, null, null, true, utf16.Redactions);
            Require(encoded.Events.Count == 2 && encoded.Events[0].Bytes.SequenceEqual(Encoding.Unicode.GetBytes("é [REDACTED:s]\r\n")) && encoded.Events[1].Bytes.SequenceEqual(Encoding.UTF8.GetBytes("é [REDACTED:s]\n")) && encoded.Redactions == 2, "A redacted capture of two encodings");

            // Outside a redaction a capture holds the native blocks, whatever the analysis does with them.
            var raw = new Queue<EngineReply>([Block("stdout", "one sec"), Block("stdout", "ret\n"), new EngineReply(new { Data = new { Completed = true, Execution = (object?)null } }, [])]);
            var native = new RecallCollector(new("All", "Head"));
            var plain = new QuietRuntime
            {
                InvocationId = "i", Lifecycle = "Running", Exchange = (_, _) => raw.Dequeue(), RecallCollector = native,
                Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["RecordDelimiter"] = "LF", ["MaxRecordBytes"] = 64 },
            };
            Require(plain.Redactions is null && plain.CaptureComplete, "A call outside a redaction counts markers or doubts its capture");
            while (!plain.Completed) plain.ReadEvent();
            plain.CompleteStreams();
            RecallCapture blocks = native.Snapshot(plain.CaptureComplete, lines, null, plain.ArgvString, plain.Redaction is not null, plain.Redactions);
            Require(blocks.Events.Select(item => Encoding.UTF8.GetString(item.Bytes)).SequenceEqual(["one sec", "ret\n"]) && !blocks.Redacted && blocks.Redactions is null && plain.CaptureComplete, "The events of a raw capture");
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

    /// <summary>Requires the refusal of a capture that could not be one.</summary>
    /// <param name="operation">Construction that must fail.</param>
    private static void RejectCode(Action operation)
    {
        bool rejected = false;
        try { operation(); } catch (ArgumentException error) when (error.Message == "InvalidRecallCapture") { rejected = true; }
        Require(rejected, "A capture that counts markers of raw output, or fewer than none, was accepted");
    }

    /// <summary>Requires validation or integrity rejection; does not treat assertion failures as success.</summary>
    private static async Task RejectAsync(Func<Task> operation)
    {
        bool rejected = false;
        try { await operation(); } catch (Exception e) when (e is IOException or InvalidDataException or ArgumentException or OverflowException or JsonException) { rejected = true; }
        Require(rejected, "malformed evidence accepted");
    }
}
