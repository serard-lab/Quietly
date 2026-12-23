using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using Quietly;

/// <summary>Literal edges of the recall core: capture validation, selections, lazy journal views, the journal reader and the store.</summary>
internal static class RecallCoreCases
{
    /// <summary>Byte analysis settings of every capture built here.</summary>
    private static readonly RecallAnalysisSettings Settings = new("Bytes", "Bytes", null, 1024);

    /// <summary>Registers the cases; the journal and store cases need QUIETLY_RECALL_TEST_ROOT.</summary>
    /// <param name="test">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> test)
    {
        await test("a recall capture bounds its labels and status at their limits, refuses an overflowing event, lists no gap when complete and skips empty blocks", () =>
        {
            Require(new RecallCapture(Id(), [], 0, true, Settings).State == "Memory", "A memory capture did not say so");
            Require(new RecallCapture(Id(), [], 0, true, Settings, recallName: new string('n', 256)).RecallName!.Length == 256, "A 256-character name was refused");
            Expect<ArgumentException>(() => new RecallCapture(Id(), [], 0, true, Settings, recallName: new string('n', 257)), "InvalidRecallName");
            Require(new RecallCapture(Id(), [], 0, true, Settings, Id(), new string('t', 256)).Transformation!.Length == 256, "A 256-character transformation was refused");
            Expect<ArgumentException>(() => new RecallCapture(Id(), [], 0, true, Settings, Id(), new string('t', 257)), "InvalidRecallProvenance");
            Require(new RecallCapture(Id(), [], 0, true, Settings, sourceStatus: new(new string('o', 32), 0, new string('e', 32))).SourceStatus is not null, "A 32-character status was refused");
            Expect<ArgumentException>(() => new RecallCapture(Id(), [], 0, true, Settings, sourceStatus: new(new string('o', 33), 0, "Executed")), "InvalidRecallSourceStatus");
            Expect<ArgumentException>(() => new RecallCapture(Id(), [], 0, true, Settings, sourceStatus: new("Success", 0, new string('e', 33))), "InvalidRecallSourceStatus");
            // The end of this event overflows: the capture refuses it as an overflow, before any order check.
            bool overflowed = false;
            try { _ = new RecallCapture(Id(), [new RecallEvent(1, "stdout", 0, long.MaxValue - 1, [1, 2])], long.MaxValue, true, Settings); }
            catch (OverflowException) { overflowed = true; }
            Require(overflowed, "An event whose end overflows was accepted");
            Require(Sample().Gaps.Count == 0, "A complete capture listed a gap");
            var collector = new RecallCollector(new("All", "Head"));
            collector.Append("stdout", []);
            collector.Append("stdout", [1]);
            RecallCapture single = collector.Snapshot(true, Settings);
            Require(single.EventCount == 1 && single.Events[0].Sequence == 1, "An empty block took a sequence");
            return Task.CompletedTask;
        });

        await test("a recall selection keeps ranges, stream filters, context windows and both budgets exact at every edge", () =>
        {
            RecallCapture capture = Sample();
            (string Label, Func<RecallSelection> Read, string Expected)[] table =
            [
                ("terminal", () => RecallReader.Read(capture, 1, "terminal", 0, long.MaxValue, 0, 20, 4096), ";True"),
                ("open range after an offset", () => RecallReader.Read(capture, 1, "stdout", 5, long.MaxValue, 0, 20, 4096), "3:stdout:5:ccc,5:stdout:8:ee;True"),
                ("range ending inside an event", () => RecallReader.Read(capture, 1, "stdout", 5, 2, 0, 20, 4096), "3:stdout:5:cc;True"),
                ("range ending where an event starts", () => RecallReader.Read(capture, 1, "stdout", 0, 4, 0, 20, 4096), "1:stdout:0:aaaa;True"),
                ("following events stay whole", () => RecallReader.Read(capture, 1, "stdout", 0, 2, 2, 20, 4096), "1:stdout:0:aa,2:stderr:0:bb,3:stdout:4:cccc;True"),
                ("a preceding event stays whole", () => RecallReader.Read(capture, 1, "stdout", 5, 2, 1, 20, 4096), "2:stderr:0:bb,3:stdout:5:cc,4:stderr:2:dd;True"),
                ("the event budget ends the following events", () => RecallReader.Read(capture, 1, "stdout", 0, long.MaxValue, 1, 1, 4096), "1:stdout:0:aaaa;False"),
            ];
            foreach (var (label, read, expected) in table)
            {
                string actual = Render(read());
                Require(actual == expected, label + ": " + actual);
            }
            // Two matches around two following events and a window of two preceding events.
            RecallCapture window = Capture(10, ("stdout", 0, 0, "a"), ("stderr", 0, 1, "b"), ("stderr", 1, 2, "b"), ("stderr", 2, 3, "ccc"), ("stderr", 5, 6, "ddd"), ("stdout", 1, 9, "e"));
            Require(Render(RecallReader.Read(window, 1, "stdout", 0, long.MaxValue, 2, 20, 6)) == "1:stdout:0:a,2:stderr:0:b,3:stderr:1:b,4:stderr:2:ccc;False", "A window flush that empties the budget: " + Render(RecallReader.Read(window, 1, "stdout", 0, long.MaxValue, 2, 20, 6)));
            Require(Render(RecallReader.Read(window, 1, "stdout", 0, long.MaxValue, 2, 20, 5)) == "1:stdout:0:a,2:stderr:0:b,3:stderr:1:b,5:stderr:5:dd;False", "A window over its byte budget: " + Render(RecallReader.Read(window, 1, "stdout", 0, long.MaxValue, 2, 20, 5)));
            Require(Render(RecallReader.Read(window, 1, "stdout", 0, long.MaxValue, 2, 4, 4096)) == "1:stdout:0:a,2:stderr:0:b,3:stderr:1:b,4:stderr:2:ccc;False", "A window flush that fills the event budget: " + Render(RecallReader.Read(window, 1, "stdout", 0, long.MaxValue, 2, 4, 4096)));
            RecallCapture twice = Capture(6, ("stderr", 0, 0, "x"), ("stdout", 0, 1, "a"), ("stderr", 1, 2, "y"), ("stderr", 2, 3, "z"), ("stderr", 3, 4, "w"), ("stdout", 1, 5, "b"));
            Require(Render(RecallReader.Read(twice, 1, "stdout", 0, long.MaxValue, 2, 20, 4096)) == "1:stderr:0:x,2:stdout:0:a,3:stderr:1:y,4:stderr:2:z,5:stderr:3:w,6:stdout:1:b;True", "A flushed window came back: " + Render(RecallReader.Read(twice, 1, "stdout", 0, long.MaxValue, 2, 20, 4096)));
            Expect<InvalidOperationException>(() => RecallReader.Reference(capture, "stdout", 0, long.MaxValue), "RecallEvidenceNotRetained");
            Expect<ArgumentException>(() => RecallReader.Reference(capture, "stdout", 1, long.MaxValue), "InvalidRecallReference");
            return Task.CompletedTask;
        });

        await test("lazy journal views count without overflow, refuse a missing index, report a truncated record and list only real gaps", async () =>
        {
            Require(new RecallJournalMetadata().RecallId == "", "The default identity changed");
            var huge = new RecallJournalMetadata { EventCount = int.MaxValue + 1L, GapCount = int.MaxValue + 1L };
            Expect<OverflowException>(() => _ = new RecallJournalEvents(Root(), huge).Count, null);
            Expect<OverflowException>(() => _ = new RecallJournalGaps(huge, []).Count, null);
            string root = Root();
            RecallCapture saved = await Save(root, Capture(7, ("stdout", 0, 0, "ab"), ("stdout", 2, 5, "cd")));
            RecallCapture opened = await RecallStore.OpenDirectoryAsync(saved.StoragePath!);
            Require(!opened.Recovered && opened.Events.Count == 2, "A completed capture was recovered or lost events");
            Expect<InvalidOperationException>(() => _ = opened.Events[2], null);
            Expect<InvalidOperationException>(() => _ = opened.Gaps[1], null);
            Require(string.Join(",", opened.Gaps.Select(gap => gap.Offset + "+" + gap.ByteCount)) == "2+3", "Gaps: " + string.Join(",", opened.Gaps.Select(gap => gap.Offset + "+" + gap.ByteCount)));
            // A last record that claims more bytes than the journal holds is a truncation, never a silent end.
            string journal = Path.Combine(saved.StoragePath!, "events.bin");
            byte[] bytes = File.ReadAllBytes(journal);
            int last = RecallJournalReader.PreambleLength + RecallJournalReader.HeaderLength + 2 + RecallJournalReader.HashLength;
            BinaryPrimitives.WriteInt32LittleEndian(bytes.AsSpan(last + 32), RecallJournalReader.MaximumBlock);
            File.WriteAllBytes(journal, bytes);
            Expect<EndOfStreamException>(() => _ = opened.Events.ToList(), "RecallJournalTruncated");
        });

        await test("the journal reader refuses a linked journal, releases a refused one, and checks headers and offsets before trusting them", async () =>
        {
            string id = Id();
            string linked = Directory.CreateDirectory(Path.Combine(Root(), id)).FullName;
            File.WriteAllBytes(Path.Combine(linked, "real.bin"), Journal(id, Frame(1, 0, 0, "ab")));
            File.CreateSymbolicLink(Path.Combine(linked, "events.bin"), Path.Combine(linked, "real.bin"));
            Expect<InvalidDataException>(() => new RecallJournalReader(linked, id, 10, false).Dispose(), "RecallStorageLinkRejected");
            // The run directory is published as evidence, which refuses links: each link goes once its refusal is proven.
            File.Delete(Path.Combine(linked, "events.bin"));
            string plain = Directory.CreateDirectory(Path.Combine(Root(), id)).FullName;
            string journal = Path.Combine(plain, "events.bin");
            File.WriteAllBytes(journal, Journal(id, Frame(1, 0, 0, "ab")));
            Expect<InvalidDataException>(() => new RecallJournalReader(plain, id, 10, false).Dispose(), "RecallJournalLengthInvalid");
            // On Windows an open handle would refuse an exclusive one: the refused reader has closed its file.
            if (OperatingSystem.IsWindows()) using (new FileStream(journal, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) { }
            // Exactly one header remains, and it is invalid: it is reported as such, not as a truncation.
            File.WriteAllBytes(journal, Journal(id, Enumerable.Repeat((byte)0xFF, RecallJournalReader.HeaderLength).ToArray()));
            using (var reader = new RecallJournalReader(plain, id, RecallJournalReader.PreambleLength + RecallJournalReader.HeaderLength, false))
                await ExpectAsync<InvalidDataException>(() => reader.ReadNextAsync(), "RecallJournalHeaderInvalid");
            File.WriteAllBytes(journal, Journal(id, Frame(1, 0, long.MaxValue - 1, "ab")));
            using (var reader = new RecallJournalReader(plain, id, new FileInfo(journal).Length, false))
                await ExpectAsync<OverflowException>(() => reader.ReadNextAsync(), null);
        });

        await test("crash recovery discards only zero suffixes within the limit, even across chunks and after the file shrank", async () =>
        {
            string id = Id();
            string directory = Directory.CreateDirectory(Path.Combine(Root(), id)).FullName;
            string journal = Path.Combine(directory, "events.bin");
            byte[] record = Frame(1, 0, 0, "ab");
            long durable = RecallJournalReader.PreambleLength + record.Length;
            async Task<string> Recover(byte[] tail, long limit, long? shrinkTo = null)
            {
                File.WriteAllBytes(journal, Journal(id, record, tail));
                using var reader = new RecallJournalReader(directory, id, limit, true, durable);
                if (shrinkTo is { } length) using (var shrink = new FileStream(journal, FileMode.Open, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete)) shrink.SetLength(length);
                try
                {
                    int events = 0;
                    while (await reader.ReadNextAsync() != null) events++;
                    return events + (reader.TruncatedTail ? " truncated" : "");
                }
                catch (InvalidDataException error) { return error.Message; }
            }
            // Zeros up to the limit are residue even when other bytes follow the limit.
            byte[] beyond = [.. new byte[100], .. Enumerable.Repeat((byte)0x7F, 10)];
            Require(await Recover(beyond, durable + 100) == "1 truncated", "Bytes past the limit were read");
            // A non-zero byte in the first chunk is corruption, even when the following chunks are zeros.
            byte[] dirty = [.. Enumerable.Repeat((byte)0x7F, 10), .. new byte[70000]];
            Require(await Recover(dirty, durable + dirty.Length) == "RecallJournalHeaderInvalid", "A non-zero suffix was discarded");
            // A file that shrank below the limit after opening ends the scan at its end.
            Require(await Recover(new byte[1036], durable + 1036, durable + RecallJournalReader.HeaderLength) == "1 truncated", "A shrunk journal was not recovered");
        });

        await test("the recall store refuses links and foreign identities, recovers counters from the journal and lists newest first", async () =>
        {
            string root = Root();
            RecallCapture first = await Save(root, Capture(2, ("stdout", 0, 0, "ab")));
            await Task.Delay(30);
            RecallCapture second = await Save(root, Capture(2, ("stdout", 0, 0, "cd")));
            // A directory not named by an identity is skipped even when it holds a manifest.
            string notes = Directory.CreateDirectory(Path.Combine(root, "notes")).FullName;
            File.Copy(Path.Combine(first.StoragePath!, "manifest.json"), Path.Combine(notes, "manifest.json"));
            Directory.CreateDirectory(Path.Combine(root, Id()));
            Require(string.Join(",", (await RecallStore.ListAsync(root)).Select(info => info.RecallId)) == second.RecallId + "," + first.RecallId, "The listing is not newest first, or kept a foreign directory");
            string foreign = Id();
            Directory.Move(first.StoragePath!, Path.Combine(root, foreign));
            await ExpectAsync<InvalidDataException>(() => RecallStore.OpenAsync(root, foreign), "RecallStoreIdentityMismatch");

            string links = Root();
            Directory.CreateSymbolicLink(Path.Combine(links, second.RecallId), second.StoragePath!);
            await ExpectAsync<InvalidDataException>(() => RecallStore.OpenAsync(links, second.RecallId), "RecallStorageLinkRejected");
            await ExpectAsync<InvalidDataException>(() => RecallStore.ListAsync(links), "RecallStorageLinkRejected");
            // Deletes the directory link, not its target. The run directory is published as evidence, which refuses links.
            Directory.Delete(Path.Combine(links, second.RecallId));
            Require(Directory.Exists(second.StoragePath!), "Deleting the directory link removed its target");
            string copy = Directory.CreateDirectory(Path.Combine(Root(), second.RecallId)).FullName;
            File.Copy(Path.Combine(second.StoragePath!, "manifest.json"), Path.Combine(copy, "manifest.json"));
            File.Copy(Path.Combine(second.StoragePath!, "events.bin"), Path.Combine(copy, "real.bin"));
            File.CreateSymbolicLink(Path.Combine(copy, "events.bin"), Path.Combine(copy, "real.bin"));
            await ExpectAsync<InvalidDataException>(() => RecallStore.OpenDirectoryAsync(copy), "RecallStorageLinkRejected");
            File.Delete(Path.Combine(copy, "events.bin"));
            string manifestLink = Directory.CreateDirectory(Path.Combine(Root(), second.RecallId)).FullName;
            File.CreateSymbolicLink(Path.Combine(manifestLink, "manifest.json"), Path.Combine(second.StoragePath!, "manifest.json"));
            await ExpectAsync<InvalidDataException>(() => RecallStore.ReadManifestAsync(manifestLink), "RecallStorageLinkRejected");
            File.Delete(Path.Combine(manifestLink, "manifest.json"));

            // An active recording is read up to its last checkpoint only.
            await using (RecallJournalWriter writer = await RecallStore.CreateAsync(Root(), null, Settings))
            {
                await writer.AppendAsync("stdout", [1, 2, 3]);
                RecallCapture active = await RecallStore.OpenDirectoryAsync(writer.DirectoryPath);
                Require(active.State == "Recording" && active.EventCount == 0, "An active recording was read past its checkpoint: " + active.EventCount);
                await writer.CompleteAsync(true, null);
            }
            // An interrupted journal takes the larger of the manifest and journal ends, with a trailing gap only for the manifest.
            RecallJournalMetadata metadata = await RecallStore.ReadManifestAsync(second.StoragePath!);
            async Task<RecallCapture> Interrupted(RecallJournalMetadata changed)
            {
                await RecallStore.WriteManifestAsync(second.StoragePath!, changed with { State = "Interrupted" });
                return await RecallStore.OpenDirectoryAsync(second.StoragePath!);
            }
            RecallCapture longer = await Interrupted(metadata with { ReceivedBytes = 5 });
            Require(longer.ReceivedBytes == 5 && longer.Gaps.Count == 1 && longer.Recovered, "A manifest end past the journal: " + longer.ReceivedBytes + " " + longer.Gaps.Count);
            RecallCapture even = await Interrupted(metadata);
            Require(even.ReceivedBytes == 2 && even.Gaps.Count == 0, "Equal ends: " + even.ReceivedBytes + " " + even.Gaps.Count);
            RecallCapture shorter = await Interrupted(metadata with { ReceivedBytes = 0, StoredBytes = 0, DurableBytes = 0, EventCount = 0, JournalLength = RecallJournalReader.PreambleLength });
            Require(shorter.ReceivedBytes == 2 && shorter.EventCount == 1 && shorter.Gaps.Count == 0, "A journal end past the manifest: " + shorter.ReceivedBytes + " " + shorter.EventCount);
        });

        await test("recall manifests are read up to their limit, validated before every write, published with bounded retries and sized for their largest checkpoint", async () =>
        {
            string root = Root();
            RecallCapture saved = await Save(root, Capture(2, ("stdout", 0, 0, "ab")));
            string directory = saved.StoragePath!, manifest = Path.Combine(directory, "manifest.json");
            byte[] original = File.ReadAllBytes(manifest);
            File.WriteAllBytes(manifest, [.. original, .. Enumerable.Repeat((byte)' ', RecallStore.ManifestLimit - original.Length)]);
            Require((await RecallStore.ReadManifestAsync(directory)).RecallId == saved.RecallId, "A manifest at the limit was refused");
            File.WriteAllBytes(manifest, [.. original, .. Enumerable.Repeat((byte)' ', RecallStore.ManifestLimit + 1 - original.Length)]);
            await ExpectAsync<InvalidDataException>(() => RecallStore.ReadManifestAsync(directory), "RecallManifestLimit");
            File.WriteAllBytes(manifest, original);
            // Another reader may hold the manifest open while it is read.
            using (new FileStream(manifest, FileMode.Open, FileAccess.Read, FileShare.Read))
                Require((await RecallStore.ReadManifestAsync(directory)).RecallId == saved.RecallId, "A shared manifest could not be read");
            RecallJournalMetadata metadata = await RecallStore.ReadManifestAsync(directory);
            await ExpectAsync<InvalidDataException>(() => RecallStore.WriteManifestAsync(directory, metadata with { StoredBytes = -1 }), "RecallManifestInvalid");
            Require(File.ReadAllBytes(manifest).SequenceEqual(original), "Invalid metadata replaced the manifest");

            // Windows reports a held or occupied destination as either an I/O failure or a denied access.
            async Task<bool> Refused()
            {
                try { await RecallStore.WriteManifestAsync(directory, metadata); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return true; }
                return false;
            }
            var clock = new RecordingClock();
            RecallStore.PublishClock = clock;
            try
            {
                // A destination that never accepts the move is tried four times, with growing pauses between attempts.
                if (OperatingSystem.IsWindows())
                {
                    using (new FileStream(manifest, FileMode.Open, FileAccess.Read, FileShare.None))
                        Require(await Refused(), "A held manifest was replaced");
                    Require(clock.Taken() == "25,50,75", "Pauses while the manifest was held: " + clock.Taken());
                }
                File.Delete(manifest);
                Directory.CreateDirectory(manifest);
                Require(await Refused() && clock.Taken() == "25,50,75", "Pauses before a refused publish: " + clock.Taken());
                Require(!Directory.EnumerateFiles(directory, "manifest-*").Any(), "A failed publish left its temporary file");
            }
            finally { RecallStore.PublishClock = TimeProvider.System; }

            var largest = new RecallJournalMetadata { Version = 3, RecallId = "0123456789abcdef0123456789abcdef", CreatedUtc = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero) };
            // 62936 is the longest command line whose largest checkpoint fills the manifest limit exactly.
            RecallStore.EnsureManifestCapacity(largest with { ArgvString = new string('a', 62936) });
            Expect<InvalidDataException>(() => RecallStore.EnsureManifestCapacity(largest with { ArgvString = new string('a', 62937) }), "RecallManifestLimit");
            var valid = new RecallJournalMetadata { RecallId = Id() };
            RecallStore.Validate(valid with { RecallName = new string('n', 256) });
            Expect<InvalidDataException>(() => RecallStore.Validate(valid with { RecallName = new string('n', 257) }), "RecallManifestInvalid");
            // Counters whose journal length overflows are refused even when the stated length matches the wrapped value.
            long stored = long.MaxValue - 10;
            long wrapped = unchecked(RecallJournalReader.PreambleLength + stored + 2 * (RecallJournalReader.HeaderLength + RecallJournalReader.HashLength));
            bool rejected = false;
            try { RecallStore.Validate(valid with { ReceivedBytes = long.MaxValue, StoredBytes = stored, EventCount = 2, JournalLength = wrapped }); }
            catch (OverflowException) { rejected = true; }
            Require(rejected, "Overflowing counters were accepted");
        });
    }

    /// <summary>Five events over two streams, 14 observed bytes, all retained.</summary>
    private static RecallCapture Sample() => Capture(14, ("stdout", 0, 0, "aaaa"), ("stderr", 0, 4, "bb"), ("stdout", 4, 6, "cccc"), ("stderr", 2, 10, "dd"), ("stdout", 8, 12, "ee"));

    /// <summary>A capture of numbered ASCII events.</summary>
    /// <param name="received">Observed bytes, at least the end of the last event.</param>
    /// <param name="events">Stream, stream offset, observed offset and text of each event, in order.</param>
    private static RecallCapture Capture(long received, params (string Stream, long Offset, long Observed, string Text)[] events) =>
        new(Id(), events.Select((item, index) => new RecallEvent(index + 1, item.Stream, item.Offset, item.Observed, Encoding.ASCII.GetBytes(item.Text))), received, true, Settings);

    /// <summary>Saves a capture under the root, in the directory its identity names.</summary>
    private static Task<RecallCapture> Save(string root, RecallCapture capture) => RecallStore.SaveDirectoryAsync(capture, Path.Combine(root, capture.RecallId));

    /// <summary>A new canonical identity.</summary>
    private static string Id() => Guid.NewGuid().ToString("N");

    /// <summary>A fresh directory under QUIETLY_RECALL_TEST_ROOT.</summary>
    private static string Root()
    {
        string root = Environment.GetEnvironmentVariable("QUIETLY_RECALL_TEST_ROOT") ?? throw new InvalidOperationException("RecallTestRootRequired");
        return Directory.CreateDirectory(Path.Combine(root, Id())).FullName;
    }

    /// <summary>A journal: the preamble of the identity, then the given parts.</summary>
    private static byte[] Journal(string id, params byte[][] parts) => [.. "QRECALL2"u8.ToArray(), .. Guid.ParseExact(id, "N").ToByteArray(), .. parts.SelectMany(part => part)];

    /// <summary>One authenticated stdout record.</summary>
    private static byte[] Frame(long sequence, long offset, long observed, string text)
    {
        byte[] payload = Encoding.ASCII.GetBytes(text);
        byte[] frame = new byte[RecallJournalReader.HeaderLength + payload.Length + RecallJournalReader.HashLength];
        BinaryPrimitives.WriteUInt32LittleEndian(frame, 0x32564551);
        frame[4] = 1;
        BinaryPrimitives.WriteInt64LittleEndian(frame.AsSpan(8), sequence);
        BinaryPrimitives.WriteInt64LittleEndian(frame.AsSpan(16), offset);
        BinaryPrimitives.WriteInt64LittleEndian(frame.AsSpan(24), observed);
        BinaryPrimitives.WriteInt32LittleEndian(frame.AsSpan(32), payload.Length);
        payload.CopyTo(frame, RecallJournalReader.HeaderLength);
        SHA256.HashData(frame.AsSpan(0, RecallJournalReader.HeaderLength + payload.Length), frame.AsSpan(RecallJournalReader.HeaderLength + payload.Length));
        return frame;
    }

    /// <summary>Renders a selection as sequence:stream:offset:text items and its completeness.</summary>
    private static string Render(RecallSelection selection) =>
        string.Join(",", selection.Select(item => $"{item.Sequence}:{item.Stream}:{item.Offset}:{Encoding.ASCII.GetString(item.Bytes)}")) + ";" + selection.SelectionComplete;

    /// <summary>Requires an action to fail with an exception of the type, and with the message when one is given.</summary>
    private static void Expect<T>(Action action, string? message) where T : Exception
    {
        try { action(); }
        catch (T error) when (message is null || error.Message == message) { return; }
        throw new InvalidOperationException("Expected " + typeof(T).Name + " " + message);
    }

    /// <summary>Requires an operation to fail with an exception of the type, and with the message when one is given.</summary>
    private static async Task ExpectAsync<T>(Func<Task> operation, string? message) where T : Exception
    {
        try { await operation(); }
        catch (T error) when (message is null || error.Message == message) { return; }
        throw new InvalidOperationException("Expected " + typeof(T).Name + " " + message);
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }

    /// <summary>A clock that records every pause and ends it at once.</summary>
    private sealed class RecordingClock : TimeProvider
    {
        /// <summary>Requested pauses, in order.</summary>
        private readonly List<TimeSpan> pauses = [];

        /// <summary>Returns the pauses taken since the last call, in milliseconds, and forgets them.</summary>
        internal string Taken()
        {
            lock (pauses)
            {
                string taken = string.Join(",", pauses.Select(pause => pause.TotalMilliseconds));
                pauses.Clear();
                return taken;
            }
        }

        /// <inheritdoc />
        public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
        {
            lock (pauses) pauses.Add(dueTime);
            ThreadPool.QueueUserWorkItem(_ => callback(state));
            return new Ended();
        }

        /// <summary>A timer that already fired.</summary>
        private sealed class Ended : ITimer
        {
            /// <inheritdoc />
            public bool Change(TimeSpan dueTime, TimeSpan period) => false;
            /// <inheritdoc />
            public void Dispose() { }
            /// <inheritdoc />
            public ValueTask DisposeAsync() => ValueTask.CompletedTask;
        }
    }
}
