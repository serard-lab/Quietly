using Quietly;

/// <summary>Every refusal of the public recall event, capture and collector constructors.</summary>
internal static class RecallValidationCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("recall events and captures accept every stream and refuse each malformed identity, setting, status, order and offset", () =>
        {
            foreach (string stream in new[] { "stdout", "stderr", "terminal" })
                Require(new RecallEvent(1, stream, 0, 0, [1]).Stream == stream, "A stream was refused: " + stream);
            foreach (Action malformed in new Action[]
            {
                () => _ = new RecallEvent(0, "stdout", 0, 0, [1]), () => _ = new RecallEvent(1, "stdout", -1, 0, [1]),
                () => _ = new RecallEvent(1, "stdout", 0, -1, [1]), () => _ = new RecallEvent(1, "stdout", 0, 0, []),
                () => _ = new RecallEvent(1, "stdin", 0, 0, [1]),
            })
                Refuse(malformed, "InvalidRecallEvent");

            string id = Guid.NewGuid().ToString("N"), parent = Guid.NewGuid().ToString("N");
            var text = new RecallAnalysisSettings("Utf8", "Utf8", null, 10);
            var status = new RecallSourceStatus("Success", 0, "Observed");
            RecallCapture Capture(string? name = null, string? from = null, string? transformation = null, string? capture = null, long received = 0,
                RecallAnalysisSettings? settings = null, RecallSourceStatus? source = null, params RecallEvent[] events) =>
                new(capture ?? id, events, received, true, settings ?? text, from, transformation, source, name);

            RecallCapture valid = Capture("label", parent, "Decoded", null, 0, new RecallAnalysisSettings("Bytes", "Bytes", "\n", 1), status);
            Require(valid.RecallName == "label" && valid.ParentCaptureId == parent && valid.SourceStatus == status, "A valid capture was changed");
            string over = new('x', 257), wide = new('x', 33);
            foreach (var (malformed, code) in new (Action, string)[]
            {
                (() => Capture(" "), "InvalidRecallName"), (() => Capture(over), "InvalidRecallName"),
                (() => Capture(null, null, "Decoded"), "InvalidRecallProvenance"), (() => Capture(null, parent), "InvalidRecallProvenance"),
                (() => Capture(null, "not-a-guid", "Decoded"), "InvalidRecallProvenance"), (() => Capture(null, id, "Decoded"), "InvalidRecallProvenance"),
                (() => Capture(null, parent, " "), "InvalidRecallProvenance"), (() => Capture(null, parent, over), "InvalidRecallProvenance"),
                (() => Capture(capture: "not-a-guid"), "InvalidRecallCapture"), (() => Capture(received: -1), "InvalidRecallCapture"),
                (() => Capture(settings: text with { MaxRecordBytes = 0 }), "InvalidRecallCapture"), (() => Capture(settings: text with { RecordDelimiter = "" }), "InvalidRecallCapture"),
                (() => Capture(settings: text with { RecordByte = -1 }), "InvalidRecallCapture"), (() => Capture(settings: text with { RecordByte = 256 }), "InvalidRecallCapture"),
                (() => Capture(settings: text with { RecordByte = 0, RecordDelimiter = "\n" }), "InvalidRecallCapture"),
                (() => Capture(settings: text with { StdOutEncoding = "Lines" }), "InvalidRecallCapture"), (() => Capture(settings: text with { StdErrEncoding = "Lines" }), "InvalidRecallCapture"),
                (() => Capture(settings: text with { StdOutEncoding = "bytes" }), "InvalidRecallCapture"), (() => Capture(settings: text with { StdErrEncoding = "Text" }), "InvalidRecallCapture"),
                (() => Capture(settings: text with { StdOutEncoding = null! }), "InvalidRecallCapture"),
                (() => Capture(source: status with { Outcome = " " }), "InvalidRecallSourceStatus"), (() => Capture(source: status with { Outcome = wide }), "InvalidRecallSourceStatus"),
                (() => Capture(source: status with { EffectStatus = " " }), "InvalidRecallSourceStatus"), (() => Capture(source: status with { EffectStatus = wide }), "InvalidRecallSourceStatus"),
                (() => Capture(received: 4, events: [new(2, "stdout", 0, 1, [1]), new(1, "stderr", 0, 2, [1])]), "InvalidRecallOrder"),
                (() => Capture(received: 4, events: [new(1, "stdout", 0, 0, [1, 2]), new(2, "stderr", 0, 1, [1])]), "InvalidRecallOrder"),
                (() => Capture(received: 1, events: [new(1, "stdout", 0, 0, [1, 2])]), "InvalidRecallOrder"),
                (() => Capture(received: 4, events: [new(1, "stdout", 0, 0, [1, 2]), new(2, "stdout", 1, 2, [1])]), "InvalidRecallOrder"),
                (() => Capture(received: 4, events: [new(1, "stdout", 1, 0, [1])]), "InvalidRecallOffset"),
                (() => Capture(received: 4, events: [new(1, "stdout", 0, 0, [1]), new(2, "stderr", 2, 2, [1])]), "InvalidRecallOffset"),
                (() => Capture(received: 4, events: [new(3, "stdout", 0, 1, [1])]), "InvalidRecallOffset"),
            })
                Refuse(malformed, code);

            RecallCapture gapped = Capture(received: 6, events: [new(1, "stdout", 0, 0, [1]), new(3, "stderr", 1, 3, [1])]);
            Require(gapped.Gaps.Select(gap => (gap.Offset, gap.ByteCount)).SequenceEqual([(1L, 2L), (4L, 2L)]), "Gaps were not derived from the observed offsets");
            Refuse(() => valid.AttachMemorySnapshot(gapped), "RecallMemoryIdentityMismatch");

            var collector = new RecallCollector(new RecallOptions("All", "Head"));
            Refuse(() => collector.Append("stdin", [1]), "InvalidRecallStream");
            collector.Append("stdout", []);
            Require(collector.Snapshot(true, text).EventCount == 0, "An empty block was recorded");
            return Task.CompletedTask;
        });
    }

    /// <summary>Registers the manifest cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunManifestAsync(Func<string, Func<Task>, Task> run)
    {
        await run("recall manifests accept every state and version and refuse each inconsistent counter", () =>
        {
            string id = Guid.NewGuid().ToString("N");
            static RecallJournalMetadata Sized(RecallJournalMetadata m) => m with { JournalLength = RecallJournalReader.PreambleLength + m.StoredBytes + m.EventCount * (RecallJournalReader.HeaderLength + RecallJournalReader.HashLength) };
            RecallJournalMetadata valid = Sized(new RecallJournalMetadata { RecallId = id, RecallName = "label", State = "Completed", ReceivedBytes = 10, StoredBytes = 4, DurableBytes = 4, EventCount = 2, GapCount = 3 });
            foreach (string state in new[] { "Recording", "Completed", "Failed", "Interrupted" }) RecallStore.Validate(valid with { State = state });
            RecallStore.Validate(valid with { ArgvString = "tool --flag" });
            foreach (RecallJournalMetadata malformed in new[]
            {
                valid with { Version = 2 }, valid with { Version = 3, ArgvString = "tool" }, valid with { Version = 4 }, valid with { ArgvString = " " }, valid with { Version = 6 },
                valid with { RecallId = Guid.Parse(id).ToString("D") }, valid with { RecallName = " " }, valid with { RecallName = new string('x', 257) },
                valid with { State = "Memory" }, Sized(valid with { ReceivedBytes = 3 }), valid with { ReceivedBytes = -1, StoredBytes = -1 },
                Sized(valid with { DurableBytes = -1 }), Sized(valid with { DurableBytes = 5 }), Sized(valid with { EventCount = -1, GapCount = 0 }),
                Sized(valid with { EventCount = 5 }), Sized(valid with { GapCount = -1 }), Sized(valid with { GapCount = 4 }), valid with { JournalLength = valid.JournalLength + 1 },
            })
            {
                string observed = "";
                try { RecallStore.Validate(malformed); } catch (InvalidDataException error) { observed = error.Message; }
                Require(observed == "RecallManifestInvalid", "A malformed manifest was accepted: " + malformed);
            }
            Require(RecallStore.RootFrom("data", "home") == Path.Combine("data", "Quietly", "recalls")
                && RecallStore.RootFrom("", "home") == Path.Combine("home", ".local", "share", "Quietly", "recalls"), "The default root moved");
            string unavailable = "";
            try { RecallStore.RootFrom("", ""); } catch (IOException error) { unavailable = error.Message; }
            Require(unavailable == "RecallUserDataDirectoryUnavailable", "A host without a home directory got a root");
            return Task.CompletedTask;
        });
    }

    /// <summary>Requires that an action fails with the given argument code.</summary>
    private static void Refuse(Action action, string code)
    {
        string observed = "";
        try { action(); } catch (ArgumentException error) { observed = error.Message; }
        Require(observed == code, "Expected " + code + ", observed '" + observed + "'");
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
