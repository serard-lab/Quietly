using System.Collections;
using System.Text;
using System.Text.Json;
using Quietly;

/// <summary>Independent invariants for compiled text framing and metadata aggregation.</summary>
internal static class SecondPassCases
{
    /// <summary>Runs six domain assertions through the existing companion case runner.</summary>
    /// <param name="run">Existing case runner.</param>
    /// <param name="store">Isolated test measurement store.</param>
    /// <param name="directory">Owned fixture directory.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, MeasurementStore store, string directory)
    {
        await run("line framing gives the same records for LF, CRLF and mixed endings at every block cut", () =>
        {
            string[] expected = ["é漢🙂", "", "a\rb", "last"];
            foreach (string[] endings in new[] { new[] { "\n", "\n", "\n" }, new[] { "\r\n", "\r\n", "\r\n" }, new[] { "\r\n", "\n", "\r\n" } })
            {
                string source = expected[0] + endings[0] + expected[1] + endings[1] + expected[2] + endings[2] + expected[3];
                byte[] bytes = Encoding.UTF8.GetBytes(source);
                for (int split = 0; split <= bytes.Length; split++)
                {
                    using var state = new TextStreamState(TextFraming.Lf, 1024);
                    var records = state.Records(state.Decode(bytes[..split])).ToList();
                    records.AddRange(state.Records(state.Decode(bytes[split..])));
                    Check(records.Select(record => record.Text).SequenceEqual(expected[..3]) && records.Select(record => record.Terminator).SequenceEqual(endings) && state.Finish() == "last",
                        $"Line endings or the cut at {split} changed the records");
                }
            }
            return Task.CompletedTask;
        });
        await run("strict CRLF framing ends a record on the pair only and keeps a lone line feed as content", () =>
        {
            byte[] bytes = Encoding.UTF8.GetBytes("a\nb\r\nc\r\r\n\r\n\n\r\nrest\r");
            for (int split = 0; split <= bytes.Length; split++)
            {
                using var state = new TextStreamState(TextFraming.CrLf, 1024);
                var records = state.Records(state.Decode(bytes[..split])).ToList();
                records.AddRange(state.Records(state.Decode(bytes[split..])));
                Check(records.Select(record => record.Text).SequenceEqual(new[] { "a\nb", "c\r", "", "\n" }) && records.All(record => record.Terminator == "\r\n") && state.Finish() == "rest\r",
                    $"Strict CRLF framing changed at cut {split}");
            }
            return Task.CompletedTask;
        });
        await run("character framing splits on its character alone and leaves carriage returns in the record", () =>
        {
            foreach (var (character, source, expected, rest) in new[]
            {
                ('\0', "a\r\0\0b", new[] { "a\r", "" }, "b"), ('|', "a\r|b\n|", new[] { "a\r", "b\n" }, ""),
                ('\n', "a\r\nb", new[] { "a\r" }, "b"), ('\r', "a\rb\r", new[] { "a", "b" }, ""),
            })
            {
                byte[] bytes = Encoding.UTF8.GetBytes(source);
                for (int split = 0; split <= bytes.Length; split++)
                {
                    using var state = new TextStreamState(TextFraming.Character, 1024, character);
                    var records = state.Records(state.Decode(bytes[..split])).ToList();
                    records.AddRange(state.Records(state.Decode(bytes[split..])));
                    Check(records.Select(record => record.Text).SequenceEqual(expected) && records.All(record => record.Terminator == character.ToString()) && state.Finish() == rest,
                        $"Character U+{(int)character:X4} framed differently at cut {split}");
                }
            }
            return Task.CompletedTask;
        });
        await run("records and their terminators rebuild the stream exactly for every framing and cut", () =>
        {
            string source = "one\ntwo\r\n\r\n\nthree\rfour\r\r\nfive";
            byte[] bytes = Encoding.UTF8.GetBytes(source);
            foreach (TextFraming framing in new[] { TextFraming.Lf, TextFraming.CrLf, TextFraming.Character })
                for (int split = 0; split <= bytes.Length; split++)
                {
                    using var state = new TextStreamState(framing, 1024, 'e');
                    var rebuilt = new StringBuilder();
                    foreach (byte[] block in new[] { bytes[..split], bytes[split..] })
                        foreach (TextRecord record in state.Records(state.Decode(block))) rebuilt.Append(record.Text).Append(record.Terminator);
                    Check(rebuilt.Append(state.Finish()).ToString() == source, $"{framing} lost or invented a character at cut {split}");
                }
            return Task.CompletedTask;
        });
        await run("Frame yields the text of the same records", () =>
        {
            using var state = new TextStreamState(TextFraming.Lf, 32);
            Check(state.Frame("a\r\nb\n").SequenceEqual(new[] { "a", "b" }) && state.Frame("c").ToArray().Length == 0 && state.Finish() == "c", "Frame and Records disagree");
            return Task.CompletedTask;
        });
        await run("text state validates its limit and frames nothing in chunk mode", () =>
        {
            foreach (int maximum in new[] { 0, -1 })
                foreach (TextFraming framing in new[] { TextFraming.Chunks, TextFraming.Lf })
                {
                    bool rejected = false;
                    try { using var invalid = new TextStreamState(framing, maximum); } catch (ArgumentOutOfRangeException error) when (error.ParamName == "maximum") { rejected = true; }
                    Check(rejected, $"Invalid record limit accepted: {framing} {maximum}");
                }
            using var single = new TextStreamState(TextFraming.Character, 1, '|');
            Check(single.Frame("x|").Single() == "x", "A one-byte record was refused");
            using var chunks = new TextStreamState(TextFraming.Chunks, 1);
            Check(chunks.Decode(Encoding.UTF8.GetBytes("é漢🙂")) == "é漢🙂", "Chunk mode changed text or applied a record limit");
            static bool Unframed(TextStreamState state)
            {
                try { _ = state.Records("x").ToArray(); return false; } catch (InvalidOperationException error) when (error.Message == "RecordDelimiterMissing") { return true; }
            }
            Check(Unframed(chunks) && chunks.Finish() == "", "Chunk text was framed without a delimiter");
            // A request is unframed unless it names a delimiter or reads one stream, which is then cut into lines.
            using TextStreamState plain = RecordFraming.TextState(new Hashtable(), 32, StrictUtf8.Instance);
            using TextStreamState lines = RecordFraming.TextState(new Hashtable { ["OnStdOut"] = "callback" }, 32, StrictUtf8.Instance);
            Check(Unframed(plain) && lines.Frame("a\nb").Single() == "a", "The framing of a request without a delimiter");
            return Task.CompletedTask;
        });
        await run("text record limits count each UTF-16 character class at its exact UTF-8 size", () =>
        {
            foreach (var (character, bytes) in new[] { ("\u007f", 1), ("\u0080", 2), ("\u07ff", 2), ("\u0800", 3), ("\uffff", 3), ("🙂", 4), ("\uDC00", 3), ("\uD83D", 3) })
            {
                string text = character + character;
                using var fits = new TextStreamState(TextFraming.Character, 2 * bytes, '|');
                Check(fits.Frame(text).ToArray().Length == 0 && fits.Finish() == text, $"U+{(int)character[0]:X4} counted more than {bytes} bytes");
                using var exceeds = new TextStreamState(TextFraming.Character, 2 * bytes - 1, '|');
                Check(TooLarge(() => _ = exceeds.Frame(text).ToArray()), $"U+{(int)character[0]:X4} counted fewer than {bytes} bytes");
            }
            return Task.CompletedTask;
        });
        await run("a record is refused at its first byte over the limit, after the records before it", () =>
        {
            using var state = new TextStreamState(TextFraming.Character, 2, '|');
            var records = new List<string>();
            bool rejected = TooLarge(() => { foreach (string record in state.Frame("ab||c|def|g")) records.Add(record); });
            Check(rejected && records.SequenceEqual(new[] { "ab", "", "c" }), "Earlier records were lost, or an oversized record was accepted");
            using var exact = new TextStreamState(TextFraming.Lf, 4);
            Check(exact.Frame(exact.Decode(Encoding.UTF8.GetBytes("🙂\n"))).Single() == "🙂", "A record of exactly the limit was refused");
            using var over = new TextStreamState(TextFraming.Lf, 1);
            Check(TooLarge(() => _ = over.Frame("é").ToArray()), "A two-byte character fitted a one-byte limit");
            return Task.CompletedTask;
        });
        await run("a carriage return before a line feed is never counted in the record, wherever the block is cut", () =>
        {
            foreach (TextFraming framing in new[] { TextFraming.Lf, TextFraming.CrLf })
            {
                foreach (string[] blocks in new[] { new[] { "abc\r\n" }, new[] { "abc\r", "\n" }, new[] { "abc", "\r\n" }, new[] { "abc", "\r", "\n" } })
                {
                    using var fits = new TextStreamState(framing, 3);
                    Check(blocks.SelectMany(block => fits.Frame(block).ToArray()).SequenceEqual(new[] { "abc" }), $"{framing}: the terminator was counted in the record when cut in {blocks.Length} blocks");
                }
                using var content = new TextStreamState(framing, 3);
                Check(content.Frame("abc\r").ToArray().Length == 0 && TooLarge(() => _ = content.Frame("d").ToArray()), $"{framing}: a carriage return followed by text was not counted");
                using var final = new TextStreamState(framing, 3);
                Check(final.Frame("abc\r").ToArray().Length == 0 && TooLarge(() => final.Finish()), $"{framing}: a final carriage return was not counted as content");
                using var kept = new TextStreamState(framing, 3);
                Check(kept.Frame("ab\r").ToArray().Length == 0 && kept.Finish() == "ab\r", $"{framing}: a final carriage return within the limit was lost");
                using var doubled = new TextStreamState(framing, 3);
                Check(TooLarge(() => _ = doubled.Frame("abc\r\r\n").ToArray()), $"{framing}: two carriage returns were both left out of the record");
            }
            using var split = new TextStreamState(TextFraming.Character, 3, '|');
            Check(TooLarge(() => _ = split.Frame("abc\r|").ToArray()), "A carriage return was left out of a record split on a character");
            return Task.CompletedTask;
        });
        await run("a completed record resets the surrogate pair and the carriage return it ended with", () =>
        {
            using var pair = new TextStreamState(TextFraming.Character, 3, '|');
            var records = new List<string>();
            bool rejected = TooLarge(() => { foreach (string record in pair.Frame("\uD83D|\uDE42x")) records.Add(record); });
            Check(records.SequenceEqual(new[] { "\uD83D" }) && rejected, "A low surrogate after a completed record was counted as the end of a pair");
            using var strict = new TextStreamState(TextFraming.CrLf, 8);
            Check(strict.Frame("a\r\n\nb\r\n").SequenceEqual(new[] { "a", "\nb" }), "A line feed after a completed record ended an empty one");
            using var lines = new TextStreamState(TextFraming.Lf, 8);
            Check(lines.Frame("a\r\n\nb\n").SequenceEqual(new[] { "a", "", "b" }), "A line feed after a completed record lost its record");
            return Task.CompletedTask;
        });
        await run("finished or disposed text state refuses every later use", () =>
        {
            foreach (bool finish in new[] { true, false })
            {
                var state = new TextStreamState(TextFraming.Lf, 8);
                if (finish) Check(state.Finish() == "", "An empty stream did not finish empty"); else state.Dispose();
                foreach (Action use in new Action[] { () => state.Decode([65]), () => _ = state.Frame("a").ToArray(), () => _ = state.Records("a").ToArray(), () => state.Finish() })
                {
                    bool refused = false;
                    try { use(); } catch (ObjectDisposedException) { refused = true; }
                    Check(refused, (finish ? "Finished" : "Disposed") + " text state was used again");
                }
            }
            return Task.CompletedTask;
        });
        await run("strict text decoding rejects invalid bytes and incomplete EOF", () =>
        {
            using var invalid = new TextStreamState(TextFraming.Chunks, 32);
            bool rejected = false; try { invalid.Decode([255]); } catch (DecoderFallbackException) { rejected = true; }
            Check(rejected, "Invalid UTF8 accepted");
            using var incomplete = new TextStreamState(TextFraming.Lf, 32);
            Check(incomplete.Decode([226, 130]) == "", "Incomplete code point was replaced");
            rejected = false; try { incomplete.Finish(); } catch (DecoderFallbackException) { rejected = true; }
            Check(rejected, "Incomplete EOF accepted");
            return Task.CompletedTask;
        });
        await run("text framing reads UTF-16 at every byte split, keeps a byte order mark and rejects what is not UTF-16", () =>
        {
            Encoding utf16 = StreamEncodings.Text("Utf16")!;
            const string text = "\uFEFFé漢🙂\r\n\r\nfin🙂";
            byte[] bytes = new UnicodeEncoding(false, false).GetBytes(text);
            for (int split = 0; split <= bytes.Length; split++)
            {
                using var state = new TextStreamState(TextFraming.CrLf, 1024, encoding: utf16);
                var records = state.Frame(state.Decode(bytes[..split])).ToList();
                records.AddRange(state.Frame(state.Decode(bytes[split..])));
                Check(records.SequenceEqual(new[] { "\uFEFFé漢🙂", "" }) && state.Finish() == "fin🙂", "UTF-16 cut at " + split + " changed the records");
            }
            using var bytewise = new TextStreamState(TextFraming.Chunks, 1, encoding: utf16);
            Check(string.Concat(bytes.Select(value => bytewise.Decode([value]))) == text && bytewise.Finish() == "", "UTF-16 read byte by byte changed");
            // The record limit counts UTF-8 bytes: the four bytes of 漢漢 in UTF-16 are six.
            using var fits = new TextStreamState(TextFraming.Character, 6, '|', utf16);
            Check(fits.Frame(fits.Decode([0x22, 0x6F, 0x22, 0x6F])).ToArray().Length == 0, "A UTF-16 record was not measured in UTF-8 bytes");
            using var exceeds = new TextStreamState(TextFraming.Character, 5, '|', utf16);
            bool large = false;
            try { _ = exceeds.Frame(exceeds.Decode([0x22, 0x6F, 0x22, 0x6F])).ToArray(); } catch (InvalidDataException error) when (error.Message == "RecordTooLarge") { large = true; }
            Check(large, "A UTF-16 record above the limit was accepted");
            // A lone low surrogate, a high surrogate without its pair, an odd last byte and an unfinished pair.
            foreach (byte[] invalid in new byte[][] { [0x00, 0xDC], [0x3D, 0xD8, 0x41, 0x00], [0x41], [0x3D, 0xD8] })
            {
                using var state = new TextStreamState(TextFraming.Chunks, 32, encoding: utf16);
                bool rejected = false;
                try { _ = state.Decode(invalid); _ = state.Finish(); } catch (DecoderFallbackException) { rejected = true; }
                Check(rejected, "Invalid UTF-16 accepted: " + Convert.ToHexString(invalid));
            }
            Check(StreamEncodings.Names.SequenceEqual(new[] { "Utf8", "Utf16", "Bytes" }) && StreamEncodings.Names.Where(name => StreamEncodings.Text(name) is null).SequenceEqual(new[] { "Bytes" })
                && new StreamEncodingNames().GetValidValues().SequenceEqual(StreamEncodings.Names) && StreamEncodings.Text("utf8") is null && StreamEncodings.Text("Utf16")!.Preamble.IsEmpty, "The encoding table changed");
            return Task.CompletedTask;
        });
        await run("gain deduplicates sources and requires matching known root deliveries", () =>
        {
            var complete = new CompletenessMeasurement(true, true);
            var native = new SourceMeasurement("native", "Business", 1, 100, 10, Complete: true);
            var accumulator = new GainAccumulator("Context");
            accumulator.Add(new MeasurementRecord("root-a", Context: "Alpha", Outcome: "Success", Completeness: complete, Sources: [native, new("probe", "Probe", 3, 5, 0, Complete: true)]));
            accumulator.Add(new MeasurementRecord("child", ParentId: "root-a", Context: "Alpha", Outcome: "Failed", Sources: [native]));
            accumulator.Add(new MeasurementRecord("root-b", Context: "alpha", Outcome: "Success", Completeness: complete, Sources: [new("terminal", "Business", 2, TerminalBytesRead: 50, Complete: true)]));
            accumulator.Add(new MeasurementRecord("root-a", DeliveryId: "delivery-a", OutputBytes: 40, Completeness: complete, Sources: [native]));
            accumulator.Add(new MeasurementRecord("root-b", DeliveryId: "delivery-b", OutputBytes: 10, Completeness: complete, Sources: [new("terminal", "Business", 2, TerminalBytesRead: 50, Complete: true)]));
            var report = accumulator.Build(true); var summary = JsonSerializer.SerializeToElement(report.Summary);
            Check(summary.GetProperty("Invocations").GetInt32() == 3 && summary.GetProperty("Roots").GetInt32() == 2, "Invocation classification changed");
            Check(summary.GetProperty("UniqueNativeSources").GetInt32() == 3 && summary.GetProperty("BusinessBytesObserved").GetInt64() == 160 && summary.GetProperty("AuxiliaryBytesObserved").GetInt64() == 5 && summary.GetProperty("StdinBytesWritten").GetInt64() == 6, "Native source de-duplication or PTY counts changed");
            Check(summary.GetProperty("ReductionBytes").GetInt64() == 110 && report.Groups.Length == 2 && report.Groups.Sum(group => group.Failures) == 1, "Reduction or case-sensitive grouping changed");
            Check(JsonSerializer.SerializeToElement(accumulator.Build(false).Summary).GetProperty("ReductionBytes").ValueKind == JsonValueKind.Null, "Limited report invented a reduction");
            foreach (bool unknownSize in new[] { false, true })
            {
                var partial = new GainAccumulator("Context");
                partial.Add(new MeasurementRecord("selected-root", Completeness: complete, Sources: [native]));
                partial.Add(new MeasurementRecord(unknownSize ? "selected-root" : "unselected-root", DeliveryId: "delivery", OutputBytes: unknownSize ? null : 10));
                var view = JsonSerializer.SerializeToElement(partial.Build(true).Summary);
                Check(view.GetProperty("ReductionBytes").ValueKind == JsonValueKind.Null, "Unrelated delivery or unknown size proved a reduction");
                if (unknownSize) Check(view.GetProperty("RootDeliveryBytes").ValueKind == JsonValueKind.Null, "Unknown delivery size became zero");
            }
            return Task.CompletedTask;
        });
        await run("gain uses exact event budgets filters and read-only missing database behavior", async () =>
        {
            for (int index = 0; index < 130; index++)
            {
                var metadata = JsonSerializer.SerializeToElement(new MeasurementRecord("gain-" + index, SessionId: "gain-session", Context: "gain-selection", Command: "fixture", Role: "Business", Outcome: "Success", Completeness: new(true, true), Sources: [new("gain-native-" + index, "Business", StdoutBytesRead: 64, Complete: true)]));
                await store.SaveAsync(metadata, "invocation");
            }
            foreach (int maximum in new[] { 129, 130 })
            {
                var request = JsonSerializer.SerializeToElement(new { From = 0L, To = DateTimeOffset.UtcNow.AddDays(1).ToUnixTimeMilliseconds(), Context = "gain-selection", SessionId = "gain-session", GroupBy = "Command", MaxEvents = maximum });
                var report = await store.GainAsync(request); var summary = JsonSerializer.SerializeToElement(report.Summary);
                Check(summary.GetProperty("Complete").GetBoolean() == (maximum == 130) && summary.GetProperty("Invocations").GetInt32() == maximum && report.Groups.Single().Key == "fixture", "Event budget or exact-boundary completeness changed");
            }
            string missing = Path.Combine(directory, "missing-gain.sqlite");
            await using var absent = new MeasurementStore(missing);
            var empty = await absent.GainAsync(JsonSerializer.SerializeToElement(new { From = 0L, To = 1L, GroupBy = "Context", MaxEvents = 1 }));
            Check(!File.Exists(missing) && JsonSerializer.SerializeToElement(empty.Summary).GetProperty("Invocations").GetInt32() == 0, "Gain created a missing database");
        });
    }

    /// <summary>Checks an independently expected invariant.</summary>
    /// <param name="condition">Required true condition.</param>
    /// <param name="message">Failure context.</param>
    private static void Check(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }

    /// <summary>True when the action refuses a record over its limit.</summary>
    /// <param name="action">Framing step expected to fail.</param>
    private static bool TooLarge(Action action)
    {
        try { action(); return false; } catch (InvalidDataException error) when (error.Message == "RecordTooLarge") { return true; }
    }
}
