using Quietly;
using System.IO.Compression;
using System.Text;
using System.Text.Json;

/// <summary>Independent byte-oracle properties and malformed archive regression cases.</summary>
internal static class RecallCases
{
    /// <summary>Registers deterministic unit, property and bounded fuzz cases.</summary>
    /// <param name="test">Existing independent assertion runner.</param>
    public static async Task RunAsync(Func<string, Func<Task>, Task> test)
    {
        var settings = new RecallAnalysisSettings("Bytes", "Bytes", null, 1024);
        await test("Recall sizes use checked IEC arithmetic", () =>
        {
            Check(RecallOptions.ParseSize("90KiB") == 92160 && RecallOptions.ParseSize("92160") == 92160 && RecallOptions.ParseSize("2mib") == 2097152 && RecallOptions.ParseSize("All") == null, "size conversion");
            Check(RecallOptions.ParseSize("1") == 1 && RecallOptions.ParseSize("3 B") == 3 && RecallOptions.ParseSize("1GiB") == 1073741824 && RecallOptions.ParseSize("all") == null, "size boundaries");
            foreach (string? value in new[] { "0", "-1", "1.5KiB", "1KB", "1e3", "99999999999999999999", "All ", "", null }) RejectCode("InvalidRecallSize", () => RecallOptions.ParseSize(value!));
            Reject(() => RecallOptions.ParseSize("9223372036854775807GiB"));
            foreach (string policy in new[] { "Tail", "HeadAndTail" }) RejectCode("UnlimitedRecallRequiresHead", () => new RecallOptions("All", policy));
            foreach (string policy in new[] { "unknown", "0", "99", "" }) RejectCode("InvalidRecallPolicy", () => new RecallOptions("1", policy));
            var unlimited = new RecallOptions("All", "head");
            Check(unlimited.MaximumBytes == null && unlimited.Policy == RecallPolicy.Head, "unlimited head");
            var bounded = new RecallOptions("2KiB", "headandtail");
            Check(bounded.MaximumBytes == 2048 && bounded.Policy == RecallPolicy.HeadAndTail, "bounded policy");
            return Task.CompletedTask;
        });
        await test("Recall transports accept zlib levels zero through nine and leave nothing behind a failure", async () =>
        {
            string work = Path.Combine(Path.GetTempPath(), "quiet-recall-zip-" + Guid.NewGuid().ToString("N"));
            string capture = Path.Combine(work, "capture"); Directory.CreateDirectory(capture);
            try
            {
                byte[] manifest = "{\"Version\":1}"u8.ToArray(), events = Enumerable.Range(0, 70000).Select(index => (byte)(index * 7)).ToArray();
                File.WriteAllBytes(Path.Combine(capture, "manifest.json"), manifest); File.WriteAllBytes(Path.Combine(capture, "events.bin"), events);
                foreach (int level in new[] { 0, 9 })
                {
                    string destination = Path.Combine(work, $"level-{level}.zip");
                    var report = await RecallZipWriter.WriteAsync(capture, destination, level);
                    using var archive = ZipFile.OpenRead(destination);
                    var member = archive.GetEntry("events.bin")!;
                    Check(report.Path == destination && report.CompressionLevel == level && archive.Entries.Count == 2 && Read(archive.GetEntry("manifest.json")!).SequenceEqual(manifest) && Read(member).SequenceEqual(events), $"Level {level} changed the members");
                    Check(level == 0 ? member.CompressedLength == events.Length : member.CompressedLength < events.Length / 10, $"Level {level} did not choose its method");
                }
                foreach (int level in new[] { -1, 10 })
                {
                    string destination = Path.Combine(work, $"invalid-{level}.zip");
                    bool rejected = false;
                    try { await RecallZipWriter.WriteAsync(capture, destination, level); } catch (ArgumentOutOfRangeException error) when (error.ParamName == "compression") { rejected = true; }
                    Check(rejected && !File.Exists(destination), $"Compression level {level} was accepted");
                }
                string empty = Path.Combine(work, "empty"); Directory.CreateDirectory(empty);
                bool failed = false;
                try { await RecallZipWriter.WriteAsync(empty, Path.Combine(work, "failed.zip"), 0); } catch (FileNotFoundException) { failed = true; }
                Check(failed && Directory.GetFiles(work).Select(Path.GetFileName).Order(StringComparer.Ordinal).SequenceEqual(new[] { "level-0.zip", "level-9.zip" }), "A failed transport left a file behind");
            }
            finally { Directory.Delete(work, true); }
        });
        await test("Recall generated retention matches independent flattened byte oracle seed 620611", () =>
        {
            var random = new Random(620611);
            for (int trial = 0; trial < 1000; trial++)
            {
                int size = random.Next(1, 150), total = random.Next(0, 500);
                byte[] expected = new byte[total]; random.NextBytes(expected);
                foreach (string policy in new[] { "Head", "Tail", "HeadAndTail" })
                {
                    var collector = new RecallCollector(new(size.ToString(), policy));
                    int at = 0;
                    while (at < total)
                    {
                        int count = Math.Min(random.Next(1, 60), total - at);
                        byte[] block = expected.AsSpan(at, count).ToArray(); collector.Append(at % 2 == 0 ? "stdout" : "stderr", block); Array.Fill(block, (byte)0); at += count;
                    }
                    var capture = collector.Snapshot(true, settings);
                    byte[] observed = capture.Events.SelectMany(e => e.Bytes).ToArray();
                    int head = (size + 1) / 2, tail = size / 2;
                    byte[] oracle = total <= size ? expected : policy == "Head" ? expected[..size] : policy == "Tail" ? expected[(total - size)..] : expected[..head].Concat(expected[(total - tail)..]).ToArray();
                    Check(observed.SequenceEqual(oracle), $"retained bytes {trial}/{policy}");
                    Check(capture.ReceivedBytes == total && capture.RetainedBytes == oracle.Length && capture.OmittedBytes == total - oracle.Length, "byte counts");
                    Check(capture.Gaps.Sum(g => g.ByteCount) == capture.OmittedBytes && capture.CaptureComplete == (total <= size), "gap completeness");
                    Check(capture.Events.Zip(capture.Events.Skip(1)).All(p => p.First.Sequence <= p.Second.Sequence && p.First.ObservedOffset + p.First.ByteCount <= p.Second.ObservedOffset), "order");
                    if (capture.Events.Count > 0) { byte old = capture.Events[0].Bytes[0]; capture.Events[0].Bytes[0] ^= 255; Check(capture.Events[0].Bytes[0] == old, "immutable bytes"); }
                }
            }
            return Task.CompletedTask;
        });
        await test("Recall All and source completeness are independent", () =>
        {
            var a = new RecallCollector(new("All", "Head")); a.Append("terminal", [0, 255, 195, 169]);
            var capture = a.Snapshot(false, settings);
            Check(capture.CaptureComplete && !capture.SourceComplete && capture.ReceivedBytes == 4 && capture.Events[0].Stream == "terminal", "unlimited incomplete source");
            var b = new RecallCollector(new("1", "Head")); Check(b.Snapshot(true, settings).ReceivedBytes == 0, "invocation isolation");
            return Task.CompletedTask;
        });
        await test("Recall references and queries preserve exact byte ranges", () =>
        {
            var collector = new RecallCollector(new("5", "HeadAndTail")); collector.Append("stdout", [0, 1, 2, 3, 4, 5, 6, 7]);
            var c = collector.Snapshot(true, settings);
            Check(RecallReader.Reference(c, "stdout", 0, 3).ByteCount == 3, "head reference");
            Check(RecallReader.Reference(c, "stdout", 6, 2).Offset == 6, "tail reference");
            Reject(() => RecallReader.Reference(c, "stdout", 2, 5));
            Check(RecallReader.Read(c, 1, "stdout", 1, 2, 0, 20, 4096).SelectMany(e => e.Bytes).SequenceEqual(new byte[] { 1, 2 }), "exact selection");
            Reject(() => new RecallCapture(Guid.NewGuid().ToString("N"), c.Events.Reverse(), 8, true, settings));
            Check(RecallDevelopment.EquivalentJson("{\"a\":1,\"b\":2}", "{\"b\":2,\"a\":1}"), "object key order is not a semantic difference");
            Check(!RecallDevelopment.EquivalentJson("[1,2]", "[2,1]"), "array order is semantic");
            return Task.CompletedTask;
        });
        await test("Recall Unicode records are invariant under generated block splits seed 19271", () =>
        {
            byte[] input = Encoding.UTF8.GetBytes("été\0漢字\0🙂\0fin");
            foreach (int seed in Enumerable.Range(19271, 150))
            {
                using var state = new TextStreamState(TextFraming.Character, 1024, '\0'); var records = new List<string>();
                foreach (byte[] block in RecallDevelopment.Fragment(input, seed, 7)) records.AddRange(state.Frame(state.Decode(block)));
                records.Add(state.Finish());
                Check(records.SequenceEqual(new[] { "été", "漢字", "🙂", "fin" }), "fragmentation changed semantic records");
            }
            return Task.CompletedTask;
        });
        await RecallDurableCases.RunAsync(test, settings);
        await RecallRedactionCases.RunAsync(test, settings);
        await RecallArchiveValidationCases.RunAsync(test, settings);
        await RecallStorageEdgeCases.RunAsync(test, settings);
        await RecallCoreCases.RunAsync(test);
        await test("Recall link cases leave no link in the run directory, whose evidence bundle refuses links", () =>
        {
            string? root = Environment.GetEnvironmentVariable("QUIETLY_RECALL_TEST_ROOT");
            if (root is null || !Directory.Exists(root)) return Task.CompletedTask;
            var options = new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = 0, IgnoreInaccessible = false };
            string[] links = new DirectoryInfo(root).EnumerateFileSystemInfos("*", options).Where(entry => entry.LinkTarget is not null).Select(entry => Path.GetRelativePath(root, entry.FullName)).Take(5).ToArray();
            Check(links.Length == 0, "Links left under the recall test root: " + string.Join(", ", links));
            return Task.CompletedTask;
        });
        await test("Recall reducer preserves explicit failure within attempt budget", async () =>
        {
            var collector = new RecallCollector(new("All", "Head"));
            collector.Append("stdout", [1, 2]); collector.Append("stderr", [99]); collector.Append("stdout", [3]);
            var reduced = await RecallDevelopment.ReduceAsync(collector.Snapshot(true, settings), c => c.Events.Any(e => e.Bytes.Contains((byte)99)), 50, 5);
            Check(reduced.Capture.Events.SelectMany(e => e.Bytes).Contains((byte)99) && reduced.Capture.RetainedBytes == 1 && reduced.Attempts <= 50 && !reduced.ProvenMinimal, "reducer");
        });
    }

    /// <summary>Throws when an independently stated invariant is false.</summary>
    private static void Check(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
    /// <summary>Reads one archive member whole.</summary>
    /// <param name="entry">Member of a small test archive.</param>
    private static byte[] Read(ZipArchiveEntry entry) { using var stream = entry.Open(); using var copy = new MemoryStream(); stream.CopyTo(copy); return copy.ToArray(); }
    /// <summary>Requires an argument failure whose message is exactly the stable code.</summary>
    /// <param name="code">Expected code.</param>
    /// <param name="operation">Operation that must fail.</param>
    private static void RejectCode(string code, Action operation) { bool rejected = false; try { operation(); } catch (ArgumentException e) when (e.Message == code) { rejected = true; } Check(rejected, "invalid input not refused with " + code); }
    /// <summary>Requires a validation failure without swallowing its own assertion.</summary>
    private static void Reject(Action operation) { bool rejected = false; try { operation(); } catch (Exception e) when (e is ArgumentException or InvalidOperationException or InvalidDataException or OverflowException) { rejected = true; } Check(rejected, "invalid input accepted"); }
    /// <summary>Requires archive or budget rejection.</summary>
    private static async Task RejectAsync(Func<Task> operation) { bool rejected = false; try { await operation(); } catch (Exception e) when (e is IOException or InvalidDataException or ArgumentException or System.Text.Json.JsonException or OverflowException) { rejected = true; } Check(rejected, "invalid archive accepted"); }
}
