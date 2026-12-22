using System.Collections;
using Quietly;

/// <summary>Journal writer, store, lazy views and reader edges over real capture directories under QUIETCLI_RECALL_TEST_ROOT.</summary>
internal static class RecallStorageEdgeCases
{
    /// <summary>Outcome stored with completed captures.</summary>
    private static readonly RecallSourceStatus Executed = new("Success", 0, "Executed");

    /// <summary>Registers the cases; they need QUIETCLI_RECALL_TEST_ROOT.</summary>
    /// <param name="test">Existing companion assertion runner.</param>
    /// <param name="settings">Analysis settings of new captures.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> test, RecallAnalysisSettings settings)
    {
        await test("the recall writer releases its files when the first manifest cannot be published", async () =>
        {
            string root = Root();
            string directory = Path.Combine(root, Guid.NewGuid().ToString("N"));
            string id = Path.GetFileName(directory);
            Exception? failure = null;
            try { await RecallJournalWriter.CreateAsync(directory, id, null, settings, null, (_, _) => throw new IOException("PublishFailed")); }
            catch (IOException error) { failure = error; }
            Require(failure?.Message == "PublishFailed", "The publish failure was lost: " + failure);
            // Both handles are closed: the directory and its files can be removed at once.
            Directory.Delete(directory, true);
        });

        await test("the recall writer refuses an existing destination or invalid metadata before creating anything, and flushes its preamble before publishing", async () =>
        {
            string root = Root();
            string existing = Path.Combine(root, Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(existing);
            await Throws<IOException>("RecallDestinationExists", () => RecallJournalWriter.CreateAsync(existing, Path.GetFileName(existing), null, settings), "existing directory");
            string file = Path.Combine(root, Guid.NewGuid().ToString("N"));
            File.WriteAllText(file, "x");
            await Throws<IOException>("RecallDestinationExists", () => RecallJournalWriter.CreateAsync(file, Path.GetFileName(file), null, settings), "existing file");
            string invalid = Path.Combine(root, Guid.NewGuid().ToString("N"));
            await Throws<InvalidDataException>("RecallManifestInvalid", () => RecallJournalWriter.CreateAsync(invalid, Path.GetFileName(invalid), null, settings, " "), "blank command");
            Require(!Directory.Exists(invalid), "Invalid metadata created a directory");
            string fresh = Path.Combine(root, Guid.NewGuid().ToString("N"));
            long seen = -1;
            await using var writer = await RecallJournalWriter.CreateAsync(fresh, Path.GetFileName(fresh), null, settings, null, async (directory, metadata) =>
            {
                seen = OnDisk(directory);
                await RecallStore.WriteManifestAsync(directory, metadata);
            });
            Require(seen == RecallJournalReader.PreambleLength, "The manifest was published before the preamble reached the file: " + seen);
            Require(!writer.FailedSnapshot().Recovered, "A failed snapshot of a live writer claimed a recovery");
        });

        await test("the recall writer flushes each append, accepts a repeated sequence, splits a large event and checks its ends before writing", async () =>
        {
            string root = Root();
            await using (var writer = await RecallStore.CreateAsync(root, null, settings))
            {
                await writer.AppendAsync("stdout", [1, 2, 3]);
                Require(OnDisk(writer.DirectoryPath) == writer.FailedSnapshot().JournalMetadata!.JournalLength, "An append stayed in the file buffer");
                // Several blocks of one native read share their sequence and stream.
                await writer.AppendEventAsync(new RecallEvent(1, "stdout", 3, 3, [4]));
                byte[] large = new byte[RecallJournalReader.MaximumBlock + 5];
                for (int index = 0; index < large.Length; index++) large[index] = (byte)(index % 251);
                await writer.AppendEventAsync(new RecallEvent(2, "stdout", 4, 4, large));
                RecallCapture capture = await writer.CompleteAsync(true, Executed);
                var events = capture.Events.ToList();
                Require(events.Count == 4 && events[2].ByteCount == RecallJournalReader.MaximumBlock && events[2].Offset == 4 && events[2].ObservedOffset == 4, "The first frame of a large event: " + events.Count);
                Require(events[3].ByteCount == 5 && events[3].Offset == 4 + RecallJournalReader.MaximumBlock && events[3].ObservedOffset == 4 + RecallJournalReader.MaximumBlock && events[3].Bytes.SequenceEqual(large.AsSpan(RecallJournalReader.MaximumBlock).ToArray()), "The second frame of a large event");
            }
            foreach (var (label, overflowing) in new[] { ("stream end", new RecallEvent(1, "stdout", long.MaxValue, 0, [1])), ("observed end", new RecallEvent(1, "stdout", 0, long.MaxValue, [1])) })
            {
                await using var writer = await RecallStore.CreateAsync(root, null, settings);
                await Overflows(() => writer.AppendEventAsync(overflowing), label);
                Require(writer.FailedSnapshot().EventCount == 0, label + ": an overflowing event was written");
            }
            await using (var writer = await RecallStore.CreateAsync(root, null, settings))
            {
                await writer.AppendEventAsync(new RecallEvent(long.MaxValue, "stdout", 0, 0, [1]));
                await Overflows(() => writer.AppendAsync("stdout", [2]), "next sequence");
            }
        });

        await test("the recall writer skips empty blocks, refuses each order violation, then records nothing more and completes as failed", async () =>
        {
            string root = Root();
            (string Label, RecallEvent Late)[] violations =
            [
                ("sequence", new RecallEvent(1, "stderr", 0, 4, [9])),
                ("stream offset", new RecallEvent(3, "stdout", 0, 4, [9])),
                ("observed offset", new RecallEvent(3, "stderr", 0, 0, [9])),
            ];
            foreach (var (label, late) in violations)
            {
                await using var writer = await RecallStore.CreateAsync(root, null, settings);
                await writer.AppendAsync("stdout", []);
                await writer.AppendAsync("stdout", [1, 2]);
                await writer.AppendAsync("stdout", [3, 4]);
                await Throws<InvalidDataException>("RecallJournalOrderInvalid", () => writer.AppendEventAsync(late), label);
                await Throws<InvalidOperationException>("RecallWriterNotRecording", () => writer.AppendAsync("stdout", [5]), label + " then append");
                RecallCapture failed = writer.FailedSnapshot();
                Require(failed.State == "Failed" && !failed.SourceComplete && failed.EventCount == 2, label + ": failed snapshot " + failed.State);
                RecallCapture completed = await writer.CompleteAsync(true, Executed);
                Require(completed.State == "Failed" && !completed.SourceComplete && completed.EventCount == 2 && completed.RetainedBytes == 4, label + ": completed " + completed.State);
            }
        });

        await test("a finished recall writer refuses to record, checkpoint or complete again, and a short received count is refused", async () =>
        {
            string root = Root();
            await using var writer = await RecallStore.CreateAsync(root, null, settings);
            await writer.AppendAsync("stdout", [1, 2, 3]);
            await Throws<InvalidDataException>("RecallReceivedCountInvalid", () => writer.CompleteAsync(true, Executed, 2), "short count");
            RecallCapture capture = await writer.CompleteAsync(true, Executed, 7);
            Require(capture.State == "Completed" && capture.ReceivedBytes == 7 && capture.Gaps.Count == 1 && capture.Gaps[0] == new RecallGap(3, 4), "A trailing gap was not recorded");
            try { capture.AttachMemorySnapshot(capture); throw new Exception("A saved capture was attached as its own memory view"); }
            catch (ArgumentException error) when (error.Message.StartsWith("RecallMemoryIdentityMismatch", StringComparison.Ordinal)) { }
            await Throws<InvalidOperationException>("RecallWriterNotRecording", () => writer.AppendAsync("stdout", [4]), "append");
            await Throws<InvalidOperationException>("RecallWriterFinished", () => writer.CheckpointAsync(), "checkpoint");
            await Throws<InvalidOperationException>("RecallWriterFinished", () => writer.CompleteAsync(true, Executed), "complete");
            await Throws<InvalidOperationException>("RecallWriterFinished", () => writer.CompleteAsync(true, Executed, 0), "complete with a short count");
        });

        await test("the recall writer checkpoints after four MiB or two seconds", async () =>
        {
            string root = Root();
            await using var writer = await RecallStore.CreateAsync(root, null, settings);
            var clock = new ManualClock();
            writer.Clock = clock;
            await writer.AppendAsync("stdout", new byte[4 * 1024 * 1024]);
            var sized = await RecallStore.ReadManifestAsync(writer.DirectoryPath);
            Require(sized.DurableBytes == 4 * 1024 * 1024, "Four MiB were not made durable: " + sized.DurableBytes);
            await writer.AppendAsync("stdout", [1]);
            Require((await RecallStore.ReadManifestAsync(writer.DirectoryPath)).DurableBytes == 4 * 1024 * 1024, "One byte forced a checkpoint");
            clock.Milliseconds = 1999;
            await writer.AppendAsync("stdout", [2]);
            Require((await RecallStore.ReadManifestAsync(writer.DirectoryPath)).DurableBytes == 4 * 1024 * 1024, "Less than two seconds forced a checkpoint");
            clock.Milliseconds = 2000;
            await writer.AppendAsync("stdout", [2]);
            Require((await RecallStore.ReadManifestAsync(writer.DirectoryPath)).DurableBytes == 4 * 1024 * 1024 + 3, "Two seconds did not force a checkpoint");
            await writer.AppendAsync("stdout", [3]);
            Require((await RecallStore.ReadManifestAsync(writer.DirectoryPath)).DurableBytes == 4 * 1024 * 1024 + 3, "A checkpoint did not restart its two-second clock");
        });

        await test("lazy recall views count, refuse negative indexes, enumerate untyped and check the journal counters", async () =>
        {
            string root = Root();
            await using var writer = await RecallStore.CreateAsync(root, null, settings);
            await writer.AppendAsync("stdout", [1, 2]);
            await writer.AppendEventAsync(new RecallEvent(2, "stderr", 0, 5, [3]));
            RecallCapture capture = await writer.CompleteAsync(true, Executed, 9);
            Require(capture.Events.Count == 2 && capture.Events[1].Stream == "stderr" && Untyped(capture.Events) == 2, "Lazy events: " + capture.Events.Count);
            Require(capture.Gaps.Count == 2 && Untyped(capture.Gaps) == 2 && capture.Gaps[0] == new RecallGap(2, 3) && capture.Gaps[1] == new RecallGap(6, 3), "Lazy gaps");
            Require(Refused(() => capture.Events[-1]) && Refused(() => capture.Gaps[-1]), "A negative index was read");
            var metadata = await RecallStore.ReadManifestAsync(capture.StoragePath!);
            foreach (var wrong in new[] { metadata with { StoredBytes = metadata.StoredBytes + 1 }, metadata with { EventCount = metadata.EventCount + 1 } })
            {
                try { _ = new RecallJournalEvents(capture.StoragePath!, wrong).ToList(); throw new Exception("Mismatched counters were read"); }
                catch (InvalidDataException error) when (error.Message == "RecallJournalCountersMismatch") { }
            }
            var gaps = new RecallJournalGaps(new RecallJournalMetadata { ReceivedBytes = 6, GapCount = 1 }, [new RecallEvent(1, "stdout", 0, 0, [1, 2]), new RecallEvent(2, "stdout", 2, 2, [3])]);
            Require(gaps.Single() == new RecallGap(3, 3), "Contiguous events produced a gap");
            Require(new RecallTransportResult("p", 0, 5, 1).Ratio is null && new RecallTransportResult("p", 4, 2, 1).Ratio == 0.5, "Transport ratio");
        });

        await test("the recall store refuses a changed journal, a renamed or oversized or null manifest, and a manifest it cannot publish", async () =>
        {
            string root = Root();
            Require((await RecallStore.ListAsync(Path.Combine(root, "missing"))).Count == 0, "A missing store listed captures");
            await using (var writer = await RecallStore.CreateAsync(root, null, settings))
            {
                await writer.AppendAsync("stdout", [1]);
                RecallCapture capture = await writer.CompleteAsync(true, Executed);
                string directory = capture.StoragePath!;
                await File.AppendAllTextAsync(Path.Combine(directory, "events.bin"), "x");
                await Throws<InvalidDataException>("RecallJournalLengthMismatch", () => RecallStore.OpenDirectoryAsync(directory), "grown journal");
                string renamed = Path.Combine(root, "renamed", Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(renamed);
                File.Copy(Path.Combine(directory, "manifest.json"), Path.Combine(renamed, "manifest.json"));
                await Throws<InvalidDataException>("RecallStoreIdentityMismatch", () => RecallStore.ListAsync(Path.GetDirectoryName(renamed)!), "renamed");
                await File.WriteAllTextAsync(Path.Combine(renamed, "manifest.json"), new string(' ', RecallStore.ManifestLimit + 1));
                await Throws<InvalidDataException>("RecallManifestLimit", () => RecallStore.ReadManifestAsync(renamed), "oversized");
                await File.WriteAllTextAsync(Path.Combine(renamed, "manifest.json"), "null");
                await Throws<InvalidDataException>("RecallManifestInvalid", () => RecallStore.ReadManifestAsync(renamed), "null");
                // A directory in place of the manifest cannot be replaced: the publish fails after its retries and leaves no temporary file.
                File.Delete(Path.Combine(renamed, "manifest.json"));
                Directory.CreateDirectory(Path.Combine(renamed, "manifest.json"));
                Exception? failure = null;
                try { await RecallStore.WriteManifestAsync(renamed, capture.JournalMetadata!); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException) { failure = error; }
                Require(failure is not null && Directory.GetFiles(renamed).Length == 0, "A failed publish was hidden or left a file: " + failure);
            }
        });

        await test("the recall store lists a live recording, then an interrupted one, with or without its lock file", async () =>
        {
            string root = Root();
            var writer = await RecallStore.CreateAsync(root, "live", settings);
            await writer.AppendAsync("stdout", [1]);
            await writer.CheckpointAsync();
            Require((await RecallStore.ListAsync(root)).Single().State == "Recording", "A live recording was not listed as recording");
            await writer.DisposeAsync();
            Require((await RecallStore.ListAsync(root)).Single().State == "Interrupted", "An abandoned recording was not listed as interrupted");
            await Throws<InvalidOperationException>("RecallWriterNotRecording", () => writer.AppendAsync("stdout", [2]), "append after disposal");
            File.Delete(Path.Combine(writer.DirectoryPath, "writer.lock"));
            RecallCapture reopened = await RecallStore.OpenDirectoryAsync(writer.DirectoryPath);
            Require(reopened.State == "Interrupted" && reopened.Recovered && reopened.RetainedBytes == 1, "A recording without its lock was not recovered: " + reopened.State);
        });

        await test("a recall selection reports its completeness and bytes, and stops at the event budget inside the preceding context", () =>
        {
            RecallEvent Event(long sequence, long offset, string text) => new(sequence, "stdout", offset, offset, System.Text.Encoding.ASCII.GetBytes(text));
            var capture = new RecallCapture(Guid.NewGuid().ToString("N"), [Event(1, 0, "a"), Event(2, 1, "bb"), Event(3, 3, "c"), Event(4, 4, "dd")], 6, false, settings);
            RecallSelection selection = RecallReader.Read(capture, 4, null, 0, long.MaxValue, 3, 2, 4096);
            Require(!selection.SelectionComplete && selection.CaptureComplete && !selection.SourceComplete && selection.Count == 2 && selection.ReturnedBytes == 3 && Untyped(selection) == 2,
                "Preceding context over the event budget: " + string.Join(",", selection.Select(item => item.Sequence)));
            Require(selection[0].Sequence == 2 && selection[1].Sequence == 3, "The latest preceding events were not kept");
            return Task.CompletedTask;
        });
    }

    /// <summary>A fresh store root under the recall test root.</summary>
    private static string Root()
    {
        string root = Environment.GetEnvironmentVariable("QUIETCLI_RECALL_TEST_ROOT") ?? throw new InvalidOperationException("RecallTestRootRequired");
        root = Path.Combine(root, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        return root;
    }

    /// <summary>A clock that moves only when a case sets it, counting milliseconds.</summary>
    private sealed class ManualClock : TimeProvider
    {
        /// <summary>Current reading.</summary>
        public long Milliseconds;
        /// <inheritdoc />
        public override long GetTimestamp() => Milliseconds;
        /// <inheritdoc />
        public override long TimestampFrequency => 1000;
    }

    /// <summary>Length of a capture journal as other readers see it.</summary>
    /// <param name="directory">Capture directory.</param>
    private static long OnDisk(string directory)
    {
        using var journal = new FileStream(Path.Combine(directory, "events.bin"), FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        return journal.Length;
    }

    /// <summary>Requires an operation to fail with an arithmetic overflow, whose message is localized.</summary>
    /// <param name="operation">Operation expected to overflow.</param>
    /// <param name="label">Case label.</param>
    private static async Task Overflows(Func<Task> operation, string label)
    {
        try { await operation(); }
        catch (OverflowException) { return; }
        catch (Exception error) { throw new Exception($"{label}: {error.GetType().Name} {error.Message}"); }
        throw new Exception(label + ": accepted");
    }

    /// <summary>Counts items through the non-generic enumerator.</summary>
    private static int Untyped(IEnumerable items)
    {
        int count = 0;
        for (var cursor = items.GetEnumerator(); cursor.MoveNext();) count++;
        return count;
    }

    /// <summary>True when reading throws an out-of-range error.</summary>
    private static bool Refused(Func<object> read)
    {
        try { _ = read(); return false; }
        catch (ArgumentOutOfRangeException) { return true; }
    }

    /// <summary>Requires an operation to fail with one exception type and stable message.</summary>
    private static async Task Throws<T>(string message, Func<Task> operation, string label) where T : Exception
    {
        try { await operation(); }
        catch (T error) when (error.Message == message) { return; }
        catch (Exception error) { throw new Exception($"{label}: {error.GetType().Name} {error.Message}"); }
        throw new Exception(label + ": accepted");
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
