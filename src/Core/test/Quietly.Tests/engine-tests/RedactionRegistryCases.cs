using System.Text;
using Quietly;

/// <summary>The values of a redaction: what may be registered, how texts, records and streams are masked, and what is counted.</summary>
internal static class RedactionRegistryCases
{
    private const string LabelRule = "InvalidRedactionLabel: use 1 to 64 letters, digits, underscores, dots or hyphens.";
    private const string OtherLabel = "InvalidRedactionLabel: the value is already redacted under another label.";
    private const string InsideMarker = "InvalidRedactionValue: the value occurs inside a redaction marker.";
    private const string MarkerHoldsValue = "InvalidRedactionLabel: the marker of this label would contain a redacted value.";
    private const string Limit = "RedactionLimitExceeded: a call redacts at most 256 values and 65536 bytes.";

    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("a redaction label is 1 to 64 plain characters and a redacted value is a non-empty valid text", () =>
        {
            var registry = new RedactionRegistry();
            foreach (string? label in new[] { null, "", new string('a', 65), "a b", "é", "a:b", "a]", "a[", "a/b", "a\n" })
                Require(Code(() => registry.Add("value", label)) == LabelRule, "Label <" + label + ">: " + Code(() => registry.Add("value", label)));
            foreach (string? value in new[] { null, "" })
                Require(Code(() => registry.Add(value, "label")) == "InvalidRedactionValue: an empty value cannot be redacted.", "An empty value: " + Code(() => registry.Add(value, "label")));
            Require(Code(() => registry.Add("a\uD800b", "label")) == "InvalidRedactionValue: the value is not valid text.", "Half a surrogate pair: " + Code(() => registry.Add("a\uD800b", "label")));
            // A refusal registers nothing.
            Require(registry.IsEmpty && !registry.Labels.Any() && ReferenceEquals(registry.Mask(Sample), Sample), "A refused value was registered");

            Require(RedactionRegistry.Marker("name") == "[REDACTED:name]", "The marker: " + RedactionRegistry.Marker("name"));
            string longest = new('b', 64);
            registry.Add("v1", "a");
            registry.Add("v2", longest);
            registry.Add("v3", "A_z.0-9");
            Require(!registry.IsEmpty && registry.Mask("v1 v2 v3") == "[REDACTED:a] [REDACTED:" + longest + "] [REDACTED:A_z.0-9]", "Accepted labels: " + registry.Mask("v1 v2 v3"));
            return Task.CompletedTask;
        });

        await run("a redacted value keeps one label, whichever way its line breaks are written", () =>
        {
            var registry = new RedactionRegistry();
            registry.Add("one", "first");
            registry.Add("one", "first");
            Require(Code(() => registry.Add("one", "second")) == OtherLabel, "A value under two labels: " + Code(() => registry.Add("one", "second")));
            Require(!registry.Labels.Any(label => label.Key == "second") && registry.Mask("one") == "[REDACTED:first]", "A refused label was kept");

            // A line break is matched as LF and as CRLF, in the text and in the bytes.
            registry.Add("a\nb\r\nc", "lines");
            foreach (string written in new[] { "a\nb\nc", "a\r\nb\r\nc", "a\nb\r\nc" })
            {
                Require(registry.Mask("<" + written + ">") == "<[REDACTED:lines]>", "A text written <" + Shown(written) + ">: " + Shown(registry.Mask("<" + written + ">")));
                Require(Text(registry.Mask(Bytes("<" + written + ">"))) == "<[REDACTED:lines]>", "Bytes written <" + Shown(written) + ">");
                registry.Add(written, "lines");
                Require(Code(() => registry.Add(written, "first")) == OtherLabel && Code(() => registry.Add(written, "new")) == OtherLabel, "A line-ending form under another label: " + Shown(written));
            }
            // The fourth spelling is a value of its own, which the three forms of the first one already own.
            Require(Code(() => registry.Add("a\r\nb\nc", "new")) == OtherLabel, "A mixed form under another label: " + Code(() => registry.Add("a\r\nb\nc", "new")));
            registry.Add("a\r\nb\nc", "lines");
            Require(registry.Mask("a\r\nb\nc") == "[REDACTED:lines]" && string.Join(",", registry.Labels.Select(label => label.Key)) == "first,lines", "The mixed form: " + Shown(registry.Mask("a\r\nb\nc")));
            // A carriage return alone is no line break.
            Require(registry.Mask("a\rb\rc") == "a\rb\rc", "A bare carriage return matched a line break");
            return Task.CompletedTask;
        });

        await run("no redacted value occurs inside a marker and no marker contains a redacted value", () =>
        {
            foreach (string inside in new[] { "[", "RED", "REDACTED", ":", "]", "D:", "[REDACTED:own]", "own", "w" })
            {
                var fresh = new RedactionRegistry();
                Require(Code(() => fresh.Add(inside, "own")) == InsideMarker && fresh.IsEmpty && !fresh.Labels.Any(), "A value inside its own marker <" + inside + ">: " + Code(() => fresh.Add(inside, "own")));
            }
            var registry = new RedactionRegistry();
            registry.Add("secret", "name");
            // The marker of a label in use is protected like the one being added.
            Require(Code(() => registry.Add("nam", "other")) == InsideMarker && Code(() => registry.Add("ame]", "name")) == InsideMarker, "A value inside a marker in use: " + Code(() => registry.Add("nam", "other")));
            Require(Code(() => registry.Add("x\nD:name", "other")) == "" && Code(() => registry.Add("D:name", "other")) == InsideMarker, "A value around a marker in use");
            Require(string.Join(",", registry.Labels.Select(label => label.Key)) == "name,other", "Labels after the refusals: " + string.Join(",", registry.Labels.Select(label => label.Key)));
            registry.Add("zz", "other");
            Require(Code(() => registry.Add("fresh", "zz")) == MarkerHoldsValue && Code(() => registry.Add("fresh", "a-secret-b")) == MarkerHoldsValue, "A marker that holds a value: " + Code(() => registry.Add("fresh", "zz")));
            Require(registry.Mask("fresh zz") == "fresh [REDACTED:other]" && registry.Labels.Count() == 2, "A refused marker was kept: " + registry.Mask("fresh zz"));
            registry.Add("fresh", "other");
            Require(registry.Mask("fresh") == "[REDACTED:other]", "A label in use refused a new value");
            return Task.CompletedTask;
        });

        await run("a redaction holds 256 values and 65536 bytes, every line-ending form counted", () =>
        {
            var registry = new RedactionRegistry();
            for (int index = 0; index < RedactionRegistry.MaximumValues; index++)
            {
                registry.Add("value-" + index.ToString("000"), "x");
                // Registering a value again takes no room.
                registry.Add("value-000", "x");
            }
            Require(Code(() => registry.Add("one-more", "x")) == Limit && registry.Mask("one-more value-255") == "one-more [REDACTED:x]", "A 257th value: " + Code(() => registry.Add("one-more", "x")));
            registry.Add("value-255", "x");

            var exact = new RedactionRegistry();
            exact.Add(new string('a', 40000), "x");
            exact.Add(new string('b', 25536), "x");
            Require(Code(() => exact.Add("c", "x")) == Limit && exact.Mask("c") == "c", "A 65537th byte: " + Code(() => exact.Add("c", "x")));
            var over = new RedactionRegistry();
            Require(Code(() => over.Add(new string('a', 65537), "x")) == Limit && over.IsEmpty && !over.Labels.Any(), "A value over the byte limit: " + Code(() => over.Add(new string('a', 65537), "x")));
            // Bytes, not characters: 'é' takes two.
            Require(Code(() => over.Add(new string('é', 32769), "x")) == Limit && Code(() => over.Add(new string('é', 32768), "x")) == "", "The limit counts characters");

            // 32766 bytes and a line break: 32767 with LF and 32768 with CRLF, together one byte under the limit.
            var lines = new RedactionRegistry();
            lines.Add(new string('a', 32766) + "\n", "x");
            Require(Code(() => lines.Add("bb", "x")) == Limit, "Both forms of a line break were not counted");
            lines.Add("b", "x");
            var wide = new RedactionRegistry();
            Require(Code(() => wide.Add(new string('a', 32767) + "\n", "x")) == Limit && wide.IsEmpty, "A value whose two forms pass the limit: " + Code(() => wide.Add(new string('a', 32767) + "\n", "x")));
            return Task.CompletedTask;
        });

        await run("a text is masked by the longest value at the leftmost place, overlapping values together, and each replacement is counted under its label", () =>
        {
            var empty = new RedactionRegistry();
            Require(ReferenceEquals(empty.Mask(Sample), Sample) && ReferenceEquals(empty.Mask(""), "") && empty.Replacements == 0, "An empty redaction changed a text");

            var registry = new RedactionRegistry();
            registry.Add("ab", "short");
            registry.Add("abcd", "long");
            registry.Add("Stéphane", "name");
            registry.Add("😀", "face");
            Require(registry.Mask("abcd abc ab a") == "[REDACTED:long] [REDACTED:short]c [REDACTED:short] a", "Longest first: " + registry.Mask("abcd abc ab a", false));
            Require(registry.Mask("xab") == "x[REDACTED:short]" && registry.Mask("abab") == "[REDACTED:short][REDACTED:short]", "A value at the end, and two side by side: " + registry.Mask("abab", false));
            Require(registry.Mask("hello Stéphane 😀!") == "hello [REDACTED:name] [REDACTED:face]!", "Characters outside ASCII: " + registry.Mask("hello Stéphane 😀!", false));
            // Matching is exact: another case or another composition is another text.
            Require(registry.Mask("AB Ab stéphane Ste\u0301phane") == "AB Ab stéphane Ste\u0301phane", "A value matched loosely");
            Require(string.Join(",", registry.Labels.Select(label => label.Key + "=" + label.Value)) == "short=5,long=1,name=1,face=1" && registry.Replacements == 8, "Counts: " + string.Join(",", registry.Labels.Select(label => label.Key + "=" + label.Value)));

            // A text that is no output of the tool is masked and not counted.
            Require(registry.Mask("ab abcd", false) == "[REDACTED:short] [REDACTED:long]" && registry.Replacements == 8, "A command line was counted: " + registry.Replacements);
            string untouched = "nothing a b here";
            Require(ReferenceEquals(registry.Mask(untouched), untouched) && ReferenceEquals(registry.Mask(untouched, false), untouched) && registry.Mask("") == "", "A text without a value was copied");

            // No part of a value stays readable beside the marker of another one: values that overlap are replaced together.
            var overlapping = new RedactionRegistry();
            overlapping.Add("abc", "first");
            overlapping.Add("bcd", "second");
            overlapping.Add("de", "third");
            overlapping.Add("zz", "run");
            Require(overlapping.Mask("abcdef") == "[REDACTED:first]f" && overlapping.Mask("abc-bcd") == "[REDACTED:first]-[REDACTED:second]", "Overlapping values: " + overlapping.Mask("abcdef", false));
            Require(overlapping.Mask("zzzzz!") == "[REDACTED:run]!" && overlapping.Mask("zzz") == "[REDACTED:run]" && overlapping.Mask("zz-z") == "[REDACTED:run]-z", "A value that overlaps itself: " + overlapping.Mask("zzzzz!", false));
            Require(string.Join(",", overlapping.Labels.Select(label => label.Key + "=" + label.Value)) == "first=2,second=1,third=0,run=3", "Counts of merged values: " + string.Join(",", overlapping.Labels.Select(label => label.Key + "=" + label.Value)));
            return Task.CompletedTask;
        });

        await run("a line for display is masked like a text, counts nothing and is read while values are registered", () =>
        {
            var empty = new RedactionRegistry();
            Require(ReferenceEquals(empty.Display(Sample), Sample) && ReferenceEquals(empty.Display(""), ""), "An empty redaction changed a displayed line");
            var registry = new RedactionRegistry();
            registry.Add("ab", "short");
            registry.Add("abcd", "long");
            Require(registry.Display("abcd abc ab a") == "[REDACTED:long] [REDACTED:short]c [REDACTED:short] a" && registry.Display("xab") == "x[REDACTED:short]", "A displayed line: " + registry.Display("abcd abc ab a"));
            Require(registry.Replacements == 0 && registry.Labels.All(label => label.Value == 0), "A displayed line was counted: " + registry.Replacements);
            string untouched = "nothing a b here";
            Require(ReferenceEquals(registry.Display(untouched), untouched) && ReferenceEquals(registry.Display(""), ""), "A displayed line without a value was copied");

            // A dashboard draws on a thread of its own while the call registers values: each line is masked with the
            // values of one moment, so it holds the first value masked and never throws.
            var shared = new RedactionRegistry();
            shared.Add("tok-0", "t0");
            using var stop = new CancellationTokenSource();
            Exception? failure = null;
            long leaked = 0, read = 0;
            var reader = new Thread(() =>
            {
                try
                {
                    while (!stop.IsCancellationRequested)
                    {
                        if (shared.Display("a tok-0 b").Contains("tok-0", StringComparison.Ordinal)) Interlocked.Increment(ref leaked);
                        Interlocked.Increment(ref read);
                    }
                }
                catch (Exception error) { failure = error; }
            });
            reader.Start();
            for (int index = 1; index < 200; index++) shared.Add("value-" + index.ToString(System.Globalization.CultureInfo.InvariantCulture), "v");
            var deadline = DateTimeOffset.UtcNow.AddSeconds(5);
            while (Interlocked.Read(ref read) < 1000 && failure is null && DateTimeOffset.UtcNow < deadline) Thread.Sleep(5);
            stop.Cancel();
            reader.Join();
            Require(failure is null && leaked == 0 && read >= 1000, "A line displayed while values were registered: " + failure?.Message + " leaked=" + leaked + " read=" + read);
            Require(shared.Display("x value-199 y") == "x [REDACTED:v] y", "The last value registered was not displayed masked");
            return Task.CompletedTask;
        });

        await run("a byte record is masked like a text, whatever surrounds the value", () =>
        {
            var empty = new RedactionRegistry();
            byte[] any = [1, 2, 3], none = [];
            Require(ReferenceEquals(empty.Mask(any), any) && ReferenceEquals(empty.Mask(none), none), "An empty redaction changed a record");
            var registry = new RedactionRegistry();
            registry.Add("pé", "word");
            // Bytes that are no text do not hide the value between them.
            byte[] masked = registry.Mask([0xFF, .. Bytes("pé"), 0x00, 0xFE, .. Bytes("p"), 0xC3]);
            Require(masked.SequenceEqual((byte[])[0xFF, .. Bytes("[REDACTED:word]"), 0x00, 0xFE, .. Bytes("p"), 0xC3]) && registry.Replacements == 1, "A record around a value: " + Convert.ToHexString(masked));
            Require(ReferenceEquals(registry.Mask(any), any) && ReferenceEquals(registry.Mask(none), none) && registry.Replacements == 1, "A record without a value was copied");
            Require(Text(registry.Mask(Bytes("pépé"))) == "[REDACTED:word][REDACTED:word]" && registry.Labels.Single().Value == 3, "Two values side by side: " + Text(registry.Mask(Bytes("pépé"))));
            return Task.CompletedTask;
        });

        await run("a stream is masked block by block: the possible start of a value waits for the bytes that settle it", () =>
        {
            var empty = new RedactionRegistry();
            var idle = new RedactionStream(empty);
            byte[] block = Bytes("secret");
            Require(ReferenceEquals(idle.Push(block), block) && idle.Finish().Length == 0, "A stream without values copied or held a block");
            // A value registered while the stream is read applies from the next block on.
            empty.Add("secret", "s");
            Require(Text(idle.Push(Bytes("a secret"))) == "a [REDACTED:s]", "A value registered during the stream: " + empty.Replacements);

            var registry = new RedactionRegistry();
            registry.Add("secret", "s");
            var stream = new RedactionStream(registry);
            Require(Text(stream.Push(Bytes("xxse"))) == "xx" && registry.Replacements == 0, "The start of a value was shown");
            Require(Text(stream.Push(Bytes("cret yy se"))) == "[REDACTED:s] yy " && registry.Replacements == 1, "A value cut by a block");
            // What was held is no value after all.
            Require(Text(stream.Push(Bytes("x"))) == "sex" && Text(stream.Push(Bytes("s"))) == "" && Text(stream.Push([])) == "" && Text(stream.Push(Bytes("ecre"))) == "", "Held bytes: " + registry.Replacements);
            Require(Text(stream.Finish()) == "secre" && stream.Finish().Length == 0 && registry.Replacements == 1, "The end of a stream inside a possible value");
            Require(Text(stream.Push(Bytes("ab"))) == "ab", "A finished stream kept bytes");

            // A longer value may still follow: the shorter one waits, and wins when the longer one does not come.
            var lengths = new RedactionRegistry();
            lengths.Add("ab", "short");
            lengths.Add("abcd", "long");
            var first = new RedactionStream(lengths);
            Require(Text(first.Push(Bytes("ab"))) == "" && Text(first.Push(Bytes("c"))) == "" && Text(first.Push(Bytes("x"))) == "[REDACTED:short]cx", "A shorter value before a longer one that did not come");
            Require(Text(first.Push(Bytes("abc"))) == "" && Text(first.Push(Bytes("d"))) == "[REDACTED:long]", "A longer value cut by a block");
            Require(Text(first.Push(Bytes("ab"))) == "" && Text(first.Finish()) == "[REDACTED:short]", "A shorter value at the end of the stream");
            Require(string.Join(",", lengths.Labels.Select(label => label.Key + "=" + label.Value)) == "short=2,long=1", "Counts over blocks: " + string.Join(",", lengths.Labels.Select(label => label.Key + "=" + label.Value)));

            // Overlapping values are one replacement over any number of blocks, and only the open end is held.
            var runs = new RedactionRegistry();
            runs.Add("aa", "run");
            runs.Add("cdX", "tail");
            runs.Add("bc", "mid");
            var run = new RedactionStream(runs);
            Require(Text(run.Push(Bytes("aaa"))) == "[REDACTED:run]" && Text(run.Push(Bytes("a"))) == "" && Text(run.Push(Bytes("aaaa"))) == "" && Text(run.Push(Bytes("x"))) == "x", "A run of an overlapping value");
            Require(Text(run.Push(Bytes("xy"))) == "xy" && runs.Replacements == 1, "The bytes after a run were taken for it: " + runs.Replacements);
            Require(Text(run.Push(Bytes("aaa"))) == "[REDACTED:run]" && Text(run.Finish()) == "" && runs.Replacements == 2, "A run that ends the stream");
            Require(Text(run.Push(Bytes("xbcd"))) == "x[REDACTED:mid]" && Text(run.Push(Bytes("e"))) == "de", "A value that an overlapping one did not complete");
            Require(Text(run.Push(Bytes("bcd"))) == "[REDACTED:mid]" && Text(run.Push(Bytes("X!"))) == "!" && runs.Replacements == 4, "A value completed by an overlapping one: " + runs.Replacements);
            return Task.CompletedTask;
        });

        await run("a UTF-16 stream is masked on its code units, wherever a block cuts them", () =>
        {
            var registry = new RedactionRegistry();
            var stream = new RedactionStream(registry, true);
            // Nothing registered: whole code units pass as they are, and a cut one waits for its second byte.
            byte[] block = Wide("ab");
            Require(ReferenceEquals(stream.Push(block), block) && stream.Finish().Length == 0, "A stream without values copied or held a block");
            Require(stream.Push([0x61, 0x00, 0x62]).SequenceEqual(Wide("a")) && stream.Push([0x00, 0x63]).SequenceEqual(Wide("b")) && stream.Push([0x00]).SequenceEqual(Wide("c")), "A code unit cut before a value was registered");
            registry.Add("pé", "word");
            Require(stream.Push(Wide("a pé")).SequenceEqual(Wide("a [REDACTED:word]")) && registry.Replacements == 1, "A value in one block");
            byte[] cut = Wide("xpéy");
            Require(stream.Push(cut[..3]).SequenceEqual(Wide("x")) && stream.Push(cut[3..5]).Length == 0 && stream.Push(cut[5..]).SequenceEqual(Wide("[REDACTED:word]y")) && registry.Replacements == 2, "A value cut inside its code units");
            Require(stream.Push(Wide("p")).Length == 0 && stream.Finish().SequenceEqual(Wide("p")) && stream.Finish().Length == 0, "The possible start of a value at the end");
            // Half a code unit at the end stays, so the decoder reports it.
            Require(stream.Push([0x70, 0x00, 0x71]).Length == 0 && stream.Finish().SequenceEqual((byte[])[0x70, 0x00, 0x71]), "A stream that ends inside a code unit");

            // The bytes of the value across two other characters are not the value, and its UTF-8 form is not looked for.
            registry.Add("ab", "pair");
            byte[] shifted = [0x01, 0x61, 0x00, 0x62, 0x00, 0x01];
            var other = new RedactionStream(registry, true);
            Require(other.Push(shifted).SequenceEqual(shifted) && other.Push(Bytes("xabx")).SequenceEqual(Bytes("xabx")) && registry.Replacements == 2, "A value matched across code units");
            // Without the flag the same bytes are read as UTF-8.
            var narrow = new RedactionStream(registry);
            Require(narrow.Push(Wide("ab")).SequenceEqual(Wide("ab")) && Text(narrow.Push(Bytes("ab"))) == "[REDACTED:pair]", "A UTF-8 stream was matched on code units");
            return Task.CompletedTask;
        });

        await run("masking a stream in blocks of any size gives what masking it whole gives, with the same counts", () =>
        {
            // Values over an alphabet that no marker uses; 'é' takes two bytes, so blocks also cut a character.
            const string alphabet = "abcé";
            var random = new Random(20261229);
            for (int round = 0; round < 400; round++)
            {
                var values = new List<(string Value, string Label)>();
                int wanted = random.Next(1, 5);
                while (values.Count < wanted)
                {
                    string value = Word(random, alphabet, random.Next(1, 5));
                    if (values.All(known => known.Value != value)) values.Add((value, "L" + (values.Count % 3)));
                }
                string text = Word(random, alphabet, random.Next(0, 41));
                string expected = Naive(text, values);
                int markers = expected.Split("[REDACTED:").Length - 1;
                string context = "round " + round + " values " + string.Join("|", values.Select(value => value.Value + ">" + value.Label)) + " text " + text;

                RedactionRegistry whole = Registry(values), record = Registry(values), blocks = Registry(values), units = Registry(values);
                Require(whole.Mask(text) == expected && whole.Replacements == markers, "Text, " + context + ": " + whole.Mask(text, false));
                Require(Text(record.Mask(Bytes(text))) == expected && record.Replacements == markers, "Record, " + context);
                byte[] narrow = Cut(random, new RedactionStream(blocks), Bytes(text));
                Require(Text(narrow) == expected && blocks.Replacements == markers, "Blocks, " + context + ": " + Text(narrow));
                byte[] wide = Cut(random, new RedactionStream(units, true), Wide(text));
                Require(wide.SequenceEqual(Wide(expected)) && units.Replacements == markers, "UTF-16 blocks, " + context + ": " + Encoding.Unicode.GetString(wide));
            }
            return Task.CompletedTask;
        });
    }

    /// <summary>A text no case registers a value of.</summary>
    private const string Sample = "plain text";

    /// <summary>A registry holding the given values.</summary>
    private static RedactionRegistry Registry(IEnumerable<(string Value, string Label)> values)
    {
        var registry = new RedactionRegistry();
        foreach (var (value, label) in values) registry.Add(value, label);
        return registry;
    }

    /// <summary>A random word over an alphabet.</summary>
    private static string Word(Random random, string alphabet, int length)
    {
        var word = new StringBuilder();
        for (int index = 0; index < length; index++) word.Append(alphabet[random.Next(alphabet.Length)]);
        return word.ToString();
    }

    /// <summary>Masks a text the slow way: at each place the longest value, extended by every value that starts inside it.</summary>
    private static string Naive(string text, List<(string Value, string Label)> values)
    {
        (string Value, string Label)? Longest(int at) => values.Where(value => string.CompareOrdinal(text, at, value.Value, 0, value.Value.Length) == 0 && at + value.Value.Length <= text.Length)
            .OrderByDescending(value => value.Value.Length).Select(value => ((string, string)?)value).FirstOrDefault();
        var output = new StringBuilder();
        int position = 0;
        while (position < text.Length)
        {
            if (Longest(position) is not { } hit) { output.Append(text[position]); position++; continue; }
            int end = position + hit.Value.Length;
            for (int inner = position + 1; inner < end; inner++)
                if (Longest(inner) is { } next) end = Math.Max(end, inner + next.Value.Length);
            output.Append("[REDACTED:").Append(hit.Label).Append(']');
            position = end;
        }
        return output.ToString();
    }

    /// <summary>Masks a stream cut into random blocks, empty ones included.</summary>
    private static byte[] Cut(Random random, RedactionStream stream, byte[] bytes)
    {
        var output = new List<byte>();
        for (int offset = 0; offset < bytes.Length;)
        {
            byte[] block = bytes[offset..Math.Min(bytes.Length, offset + random.Next(0, 6))];
            output.AddRange(stream.Push(block));
            offset += block.Length;
        }
        output.AddRange(stream.Finish());
        return [.. output];
    }

    /// <summary>Little-endian UTF-16 bytes of a text.</summary>
    private static byte[] Wide(string text) => Encoding.Unicode.GetBytes(text);

    /// <summary>UTF-8 bytes of a text.</summary>
    private static byte[] Bytes(string text) => Encoding.UTF8.GetBytes(text);

    /// <summary>Text of UTF-8 bytes.</summary>
    private static string Text(byte[] bytes) => Encoding.UTF8.GetString(bytes);

    /// <summary>A text with its line breaks spelled out.</summary>
    private static string Shown(string text) => text.Replace("\r", "\\r", StringComparison.Ordinal).Replace("\n", "\\n", StringComparison.Ordinal);

    /// <summary>The message of a redaction refusal, or an empty text when the action succeeds.</summary>
    private static string Code(Action action)
    {
        try { action(); return ""; }
        catch (RedactionException error) { return error.Message; }
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
