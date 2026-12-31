using System.Collections;
using System.Collections.Specialized;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Redaction in a runtime: the call tree that shares it, the command line, the callback on each record, the masked blocks and what a failure leaves.</summary>
internal static class RuntimeRedactionCases
{
    private const string Notes = "param($e,$r) $r.Data.Add($e.Stream + '=' + $e.Text)";

    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("a call joins the redaction of its caller or starts one with -Redact, and its callback leaves with it", () =>
        {
            var plain = new QuietRuntime { Request = new Hashtable() };
            plain.JoinRedaction(null);
            Require(plain.Redaction is null && Code(() => plain.Redact("value", "label")) == "RedactUnavailable: pass -Redact to the call.", "A call outside a redaction: " + Code(() => plain.Redact("value", "label")));
            Require(plain.RedactCommand() && plain.RedactionReport() is null, "A call outside a redaction reported one");
            plain.LeaveRedaction();
            plain.MaskErrors();

            object outer = new(), inner = new();
            var root = new QuietRuntime { Request = new Hashtable { ["Redact"] = outer } };
            root.JoinRedaction(plain);
            Require(root.Redaction is { } scope && plain.Redaction is null && scope.Callbacks.Count == 0 && scope.Registry.IsEmpty && scope.Records == 0, "A first -Redact did not start a redaction of its own");
            var child = new QuietRuntime { Request = new Hashtable() };
            child.JoinRedaction(root);
            var nested = new QuietRuntime { Request = new Hashtable { ["Redact"] = inner } };
            nested.JoinRedaction(child);
            Require(ReferenceEquals(child.Redaction, root.Redaction) && ReferenceEquals(nested.Redaction, root.Redaction), "A nested call started another redaction");

            // A callback is added when its call runs; a call without one adds nothing; no command line, no command event.
            Require(root.RedactCommand() && child.RedactCommand() && nested.RedactCommand(), "A call without a command line was stopped");
            RedactionScope shared = root.Redaction!;
            Require(shared.Callbacks.Count == 2 && ReferenceEquals(shared.Callbacks[0].Callback, outer) && ReferenceEquals(shared.Callbacks[0].Owner, root)
                && ReferenceEquals(shared.Callbacks[1].Callback, inner) && ReferenceEquals(shared.Callbacks[1].Owner, nested) && shared.Records == 0, "The callbacks of the call tree: " + shared.Callbacks.Count);
            child.LeaveRedaction();
            Require(shared.Callbacks.Count == 2, "A call without a callback withdrew one");
            nested.LeaveRedaction();
            Require(shared.Callbacks.Count == 1 && ReferenceEquals(shared.Callbacks[0].Owner, root), "A nested call left with the callback of its caller");

            // Any call of the tree registers for all of them, and a refusal keeps its code.
            child.Redact("value", "label");
            Require(shared.Registry.Mask("a value") == "a [REDACTED:label]", "A value registered by a nested call: " + shared.Registry.Mask("a value"));
            Require(Code(() => nested.Redact("", "label")) == "InvalidRedactionValue: an empty value cannot be redacted.", "A refused value: " + Code(() => nested.Redact("", "label")));
            return Task.CompletedTask;
        });

        await run("the callback of a call reads its command line before anything runs, and the runtime shows it masked from then on", () =>
        {
            WithRunspace(() =>
            {
                const string line = "tool --token s3cret é";
                var runtime = new QuietRuntime
                {
                    ArgvString = line, Data = new List<string>(),
                    Request = new Hashtable { ["Redact"] = ScriptBlock.Create("param($e,$r) $r.Data.Add(\"$($e.Stream)|$($e.Kind)|$($e.Text)|$($e.ByteCount)|$($e.Bytes.Length)|$($r.ArgvString)\"); $r.Redact('s3cret','token')") },
                };
                Require(runtime.ArgvString == line, "A command line outside a redaction: " + runtime.ArgvString);
                runtime.JoinRedaction(null);
                Require(runtime.RedactCommand() && runtime.AnalysisComplete && runtime.Errors.Count == 0, "The command event failed: " + Phases(runtime));
                Require(string.Join("#", (List<string>)runtime.Data!) == "command|Text|" + line + "|22|22|" + line, "The command event: " + string.Join("#", (List<string>)runtime.Data!));
                Require(runtime.ArgvString == "tool --token [REDACTED:token] é", "The command line after its event: " + runtime.ArgvString);
                // A command line is no output of the tool: it is read once and its masks are not counted.
                Require(runtime.Redaction!.Records == 1 && runtime.Redaction.Registry.Replacements == 0, "The command line was counted as output");

                // A nested call shows its own command line masked, and has no command event without a callback of its own.
                var child = new QuietRuntime { ArgvString = "sub s3cret", Request = new Hashtable() };
                child.JoinRedaction(runtime);
                Require(child.RedactCommand() && child.ArgvString == "sub [REDACTED:token]" && runtime.Redaction.Records == 1 && ((List<string>)runtime.Data!).Count == 1, "The command line of a nested call: " + child.ArgvString);
                var replay = new QuietRuntime { Request = new Hashtable() };
                replay.JoinRedaction(runtime);
                Require(replay.ArgvString is null, "A call without a command line got one");

                // A callback that fails here stops the call: nothing has run yet, and its message could quote the command line.
                var failing = new QuietRuntime { ArgvString = line, Request = new Hashtable { ["Redact"] = ScriptBlock.Create("param($e,$r) throw \"no $($e.Text)\"") } };
                failing.JoinRedaction(null);
                Require(!failing.RedactCommand() && !failing.AnalysisComplete && Phases(failing) == "RedactCallbackFailed/Redact", "A failed command event: " + Phases(failing));
                Require(Message(failing) == "RuntimeException at script line 1; its message is withheld." && failing.Redaction!.Records == 1, "The report of a failed command event: " + Message(failing));
            });
            return Task.CompletedTask;
        });

        await run("each text record goes through the callbacks of the call tree, outermost first, then to the log and the output with every registered value masked", () =>
        {
            WithRunspace(() =>
            {
                var (runtime, log) = Redacting("param($e,$r) $r.Data.Add('R:' + $e.Stream + '=' + $e.Text + '/' + $e.ByteCount + '/' + $e.Bytes.Length + '/' + $e.Kind); if ($e.Text -match '^key=(\\w+)') { $r.Redact($Matches[1], 'key') }");
                // The value is registered on the first record: the second, read in the same block and finished in the next, is masked after the callback read it.
                runtime.StreamBlock("stdout", Bytes("key=abc\nuse abc and ab"));
                runtime.StreamBlock("stdout", Bytes("c again\nabc"));
                runtime.CompleteStreams();
                string[] expected =
                [
                    "R:stdout=key=abc/7/7/Text", "stdout=key=[REDACTED:key]",
                    "R:stdout=use abc and abc again/21/21/Text", "stdout=use [REDACTED:key] and [REDACTED:key] again",
                    "R:stdout=[REDACTED:key]/14/14/Text", "stdout=[REDACTED:key]",
                ];
                Require(Data(runtime).SequenceEqual(expected) && runtime.AnalysisComplete, "Text records: " + string.Join("#", Data(runtime)));
                Require(log.Text == "key=[REDACTED:key]\nuse [REDACTED:key] and [REDACTED:key] again\n[REDACTED:key]", "The log of redacted records: " + log.Text);
                Require(runtime.Redaction!.Records == 3 && runtime.Redaction.Registry.Replacements == 4, "Counts: " + runtime.Redaction.Records + " " + runtime.Redaction.Registry.Replacements);

                // The callback of the caller runs first; the one of the nested call reads what it left, and the time is the reading call's.
                var (root, _) = Redacting("param($e,$r) $r.Data.Add('outer:' + $e.Text); if ($e.Text -eq 'pin 1234') { $r.Redact('1234','pin') }");
                var (child, childLog) = Redacting("param($e,$r) $r.Data.Add('inner:' + $e.Text); [Threading.Thread]::Sleep(30)", root);
                child.StreamBlock("stdout", Bytes("pin 1234\n"));
                Require(Data(root).SequenceEqual(["outer:pin 1234"]) && Data(child).SequenceEqual(["inner:pin [REDACTED:pin]", "stdout=pin [REDACTED:pin]"]) && childLog.Text == "pin [REDACTED:pin]\n",
                    "Two callbacks: " + string.Join("#", Data(root)) + " / " + string.Join("#", Data(child)));
                Require(child.CallbackMs >= 20 && root.CallbackMs == 0, "The time of a redaction callback: " + child.CallbackMs + " " + root.CallbackMs);
                child.LeaveRedaction();
                root.StreamBlock("stderr", Bytes("1234 again\n"));
                Require(Data(root).SequenceEqual(["outer:pin 1234", "outer:[REDACTED:pin] again", "stderr=[REDACTED:pin] again"]) && Data(child).Count == 2, "A callback outlived its call: " + string.Join("#", Data(child)));
                Require(root.Redaction!.Records == 2 && root.CallbackMs > 0, "Records of both calls: " + root.Redaction.Records);
            });
            return Task.CompletedTask;
        });

        await run("each byte record goes through the callback with its bytes, and with its text when it is one", () =>
        {
            WithRunspace(() =>
            {
                var (runtime, log) = Redacting("param($e,$r) $r.Data.Add('R:' + $e.Kind + '|' + $e.Text + '|' + ($e.Bytes -join ',') + '|' + $e.ByteCount); if ($e.Text -eq 'pw') { $r.Redact('pw','p') }", null,
                    ("StdOutEncoding", "Bytes"), ("StdErrEncoding", "Bytes"), ("RecordDelimiter", null), ("RecordByte", 0), ("OnOutput", ScriptBlock.Create("param($e,$r) $r.Data.Add('O:' + ($e.Bytes -join ','))")));
                runtime.StreamBlock("stdout", [112, 119, 0, 255, 112, 119, 0, 112]);
                runtime.CompleteStreams();
                byte[] marker = Bytes("[REDACTED:p]");
                string[] expected =
                [
                    "R:Bytes|pw|112,119|2", "O:" + string.Join(",", marker),
                    // A record that is no text has no Text, and is masked all the same.
                    "R:Bytes||255,112,119|3", "O:255," + string.Join(",", marker),
                    "R:Bytes|p|112|1", "O:112",
                ];
                Require(Data(runtime).SequenceEqual(expected) && runtime.AnalysisComplete, "Byte records: " + string.Join("#", Data(runtime)));
                Require(log.ToArray().SequenceEqual((byte[])[.. marker, 0, 255, .. marker, 0, 112]), "The log of redacted byte records: " + Convert.ToHexString(log.ToArray()));
                Require(runtime.Redaction!.Records == 3 && runtime.Redaction.Registry.Replacements == 2, "Counts: " + runtime.Redaction.Records + " " + runtime.Redaction.Registry.Replacements);
            });
            return Task.CompletedTask;
        });

        await run("a stream without records is masked block by block, per stream, and what a block holds back comes with the next one or the end", () =>
        {
            WithRunspace(() =>
            {
                var (chunks, log) = Redacting("param($e,$r) $r.Data.Add('R:' + $e.Stream)", null, ("RecordDelimiter", null));
                chunks.Redact("secret", "s");
                Require(chunks.StreamBlock("stdout", Bytes("my sec")) is PSObject first && Equals(first.Properties["Text"].Value, "my ") && first.Properties["Bytes"].Value is byte[] shown && shown.SequenceEqual(Bytes("my "))
                    && Equals(first.Properties["ByteCount"].Value, 3), "A block that ends inside a possible value");
                Require(chunks.StreamBlock("stdout", Bytes("ret!")) is PSObject second && Equals(second.Properties["Text"].Value, "[REDACTED:s]!"), "A value cut by a block");
                // A block that could be the start of a value is no event yet, and the other stream neither completes nor delays it.
                Require(chunks.StreamBlock("stdout", Bytes("se")) is null && Data(chunks).Count == 2 && chunks.AnalysisComplete, "A held block was dispatched: " + string.Join("#", Data(chunks)));
                Require(chunks.StreamBlock("stderr", Bytes("cret")) is PSObject other && Equals(other.Properties["Text"].Value, "cret"), "Two streams shared their held bytes");
                chunks.CompleteStreams();
                Require(Data(chunks).SequenceEqual(["stdout=my ", "stdout=[REDACTED:s]!", "stderr=cret", "stdout=se"]) && log.Text == "my [REDACTED:s]!cretse", "Text chunks: " + string.Join("#", Data(chunks)) + " " + log.Text);
                // Without records there is nothing to hand to the callback: only values registered earlier are masked.
                Require(chunks.Redaction!.Records == 0 && chunks.Redaction.Registry.Replacements == 1 && chunks.Errors.Count == 0, "A stream without records ran the callback");

                var raw = new QuietRuntime { Data = new List<string>(), Redaction = new RedactionScope(), Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["OnOutput"] = ScriptBlock.Create("param($e,$r) $r.Data.Add(($e.Bytes -join ',') + '/' + $e.ByteCount)") } };
                raw.Redact("ab", "s");
                raw.StreamBlock("stdout", [1, 97]);
                raw.StreamBlock("stdout", [98, 2, 97]);
                raw.CompleteStreams();
                Require(Data(raw).SequenceEqual(["1/1", string.Join(",", Bytes("[REDACTED:s]")) + ",2/13", "97/1"]), "Byte blocks: " + string.Join("#", Data(raw)));

                // Each stream is masked in its own encoding, the terminal in the one of stdout, before it is decoded; the log is UTF-8.
                var (mixed, mixedLog) = Redacting("param($e,$r)", null, ("RecordDelimiter", null), ("StdOutEncoding", "Utf16"));
                mixed.Redact("ab", "s");
                byte[] marker = Encoding.Unicode.GetBytes("[REDACTED:s]");
                Require(mixed.StreamBlock("stdout", Encoding.Unicode.GetBytes("ab")) is PSObject wide && wide.Properties["Bytes"].Value is byte[] masked && masked.SequenceEqual(marker), "A UTF-16 block was not masked in its bytes");
                mixed.StreamBlock("terminal", Encoding.Unicode.GetBytes("ab"));
                mixed.StreamBlock("stderr", Bytes("ab"));
                mixed.CompleteStreams();
                Require(Data(mixed).SequenceEqual(["stdout=[REDACTED:s]", "terminal=[REDACTED:s]", "stderr=[REDACTED:s]"]) && mixedLog.Text == "[REDACTED:s][REDACTED:s][REDACTED:s]" && mixed.Redaction!.Registry.Replacements == 3, "Streams of two encodings: " + string.Join("#", Data(mixed)) + " " + mixedLog.Text);
            });
            return Task.CompletedTask;
        });

        await run("a redaction callback that fails stops the analysis: its record reaches nothing and its message is withheld", () =>
        {
            WithRunspace(() =>
            {
                var (runtime, log) = Redacting("param($e,$r)\nif ($e.Text -eq 'bad') { throw \"saw $($e.Text)\" }");
                runtime.StreamBlock("stdout", Bytes("ok\nbad\nlater\n"));
                runtime.StreamBlock("stdout", Bytes("more\n"));
                runtime.CompleteStreams();
                Require(Data(runtime).SequenceEqual(["stdout=ok"]) && log.Text == "ok\n" && !runtime.AnalysisComplete, "Records after a failed callback: " + string.Join("#", Data(runtime)) + " " + log.Text);
                Require(Phases(runtime) == "RedactCallbackFailed/Redact" && Message(runtime) == "RuntimeException at script line 2; its message is withheld." && runtime.Redaction!.Records == 2, "A failed callback: " + Phases(runtime) + " " + Message(runtime));

                foreach (var (callback, message) in new (object, string)[]
                {
                    (ScriptBlock.Create("param($e,$r) 'noise'"), "CallbackUnexpectedOutput"),
                    (ScriptBlock.Create("param($e,$r) $r.Redact('x', 'bad label')"), "InvalidRedactionLabel: use 1 to 64 letters, digits, underscores, dots or hyphens."),
                    (ScriptBlock.Create("param($e,$r) $r.Redact('', 'label')"), "InvalidRedactionValue: an empty value cannot be redacted."),
                    ("no script block", "CallbackMustBeScriptBlock"),
                })
                {
                    var (refused, refusedLog) = Redacting("", null, ("Redact", callback));
                    refused.StreamBlock("stdout", Bytes("a\n"));
                    Require(Data(refused).Count == 0 && refusedLog.Writes == 0 && !refused.AnalysisComplete && Phases(refused) == "RedactCallbackFailed/Redact" && Message(refused) == message, message + ": " + Phases(refused) + " " + Message(refused));
                }

                var (records, recordsLog) = Redacting("param($e,$r) throw 'stop'", null, ("StdOutEncoding", "Bytes"), ("RecordDelimiter", null), ("RecordByte", 0));
                records.StreamBlock("stdout", [1, 0, 2, 0]);
                Require(Data(records).Count == 0 && recordsLog.Writes == 0 && Phases(records) == "RedactCallbackFailed/Redact" && records.Redaction!.Records == 1, "A byte record after a failed callback: " + Phases(records));
            });

            Require(QuietRuntime.RedactFailure(new IOException("a secret")) == "IOException; its message is withheld.", "A failure without a script line: " + QuietRuntime.RedactFailure(new IOException("a secret")));
            Require(QuietRuntime.RedactFailure(new RuntimeException("a secret")) == "RuntimeException; its message is withheld.", "A script failure without a position: " + QuietRuntime.RedactFailure(new RuntimeException("a secret")));
            Require(QuietRuntime.RedactFailure(new InvalidOperationException("a secret")) == "InvalidOperationException; its message is withheld.", "A failure that is no code of Core");
            var refusal = new RedactionException("RedactUnavailable: pass -Redact to the call.");
            Require(QuietRuntime.RedactFailure(new Exception("outer", new Exception("middle", refusal))) == refusal.Message && QuietRuntime.RedactFailure(refusal) == refusal.Message, "A refusal of the redaction lost its code");
            foreach (string code in new[] { "CallbackUnexpectedOutput", "CallbackMustBeScriptBlock" })
            {
                Require(QuietRuntime.RedactFailure(new InvalidOperationException(code)) == code, "A callback code: " + QuietRuntime.RedactFailure(new InvalidOperationException(code)));
                // Only the callback contract of Core speaks in its own words.
                Require(QuietRuntime.RedactFailure(new Exception(code)) == "Exception; its message is withheld." && QuietRuntime.RedactFailure(new Exception("outer", new InvalidOperationException(code))) == "Exception; its message is withheld.", "A foreign failure spoke: " + code);
            }
            return Task.CompletedTask;
        });

        await run("the diagnostics of a call are masked at its end, and its redaction reports counts and labels, never a value", () =>
        {
            var runtime = new QuietRuntime { Request = new Hashtable(), Redaction = new RedactionScope() };
            runtime.Redact("abc", "k");
            runtime.Redact("zzz", "z");
            runtime.AddError("Code", "Phase", "saw abc and zzz");
            runtime.Errors.Add("plain abc");
            runtime.Errors.Add(new Hashtable { ["Code"] = "abc", ["Message"] = 5 });
            runtime.Errors.Add(new Hashtable { ["Code"] = "NoMessage" });
            runtime.MaskErrors();
            Require(Message(runtime) == "saw [REDACTED:k] and [REDACTED:z]" && Equals(runtime.Errors[1], "plain abc") && Equals(((Hashtable)runtime.Errors[2])["Message"], 5) && Equals(((Hashtable)runtime.Errors[2])["Code"], "abc")
                && ((Hashtable)runtime.Errors[3]).Count == 1, "Masked diagnostics: " + Message(runtime));

            PSObject Report() => (PSObject)runtime.RedactionReport()!;
            string Labels() => string.Join(",", ((OrderedDictionary)Report().Properties["Labels"].Value).Cast<DictionaryEntry>().Select(label => label.Key + "=" + label.Value));
            // A diagnostic is no output of the tool.
            Require(Equals(Report().Properties["Records"].Value, 0L) && Equals(Report().Properties["Replacements"].Value, 0L) && Labels() == "k=0,z=0", "A report before any output: " + Labels());
            runtime.Redaction!.Records = 5;
            _ = runtime.Redaction.Registry.Mask("zzz abc zzz");
            Require(Equals(Report().Properties["Records"].Value, 5L) && Equals(Report().Properties["Replacements"].Value, 3L) && Labels() == "k=1,z=2", "A report: " + Labels());
            Require(((OrderedDictionary)Report().Properties["Labels"].Value).IsReadOnly && Report().Properties.Count() == 3, "The report can be changed, or says more");

            var outside = new QuietRuntime { Request = new Hashtable() };
            outside.AddError("Code", "Phase", "saw abc");
            outside.MaskErrors();
            Require(Message(outside) == "saw abc" && outside.RedactionReport() is null, "A call outside a redaction was masked");
            return Task.CompletedTask;
        });

        await run("a redacted call keeps for its capture what its analysis hands on: redacted records, masked blocks, and nothing once a callback failed", () =>
        {
            WithRunspace(() =>
            {
                var settings = new RecallAnalysisSettings("Utf8", "Utf8", "\n", 64);
                RecallCapture Captured(RecallCollector collector, QuietRuntime call) => collector.Snapshot(call.CaptureComplete, settings, redacted: true, redactions: call.Redactions);
                string Events(RecallCollector collector, QuietRuntime call) => string.Join("|", Captured(collector, call).Events.Select(item => item.Stream + "=" + Encoding.UTF8.GetString(item.Bytes)));

                // A value registered by the record that shows it never reaches the capture, though its block was read before; neither does the start of it that an earlier block left.
                var lines = new RecallCollector(new("All", "Head"));
                var (runtime, _) = Redacting("param($e,$r) if ($e.Text -match '^key=(\\w+)') { $r.Redact($Matches[1], 'key') }");
                runtime.RecallCollector = lines;
                runtime.StreamBlock("stdout", Bytes("key=abc\r\nuse abc\nab"));
                runtime.StreamBlock("stderr", Bytes("abc"));
                runtime.StreamBlock("stdout", Bytes("c!"));
                Require(!runtime.CaptureComplete && Events(lines, runtime) == "stdout=key=[REDACTED:key]\r\nuse [REDACTED:key]\n", "The capture of a call that still reads: " + Events(lines, runtime));
                runtime.CompleteStreams();
                Require(Events(lines, runtime) == "stdout=key=[REDACTED:key]\r\nuse [REDACTED:key]\n|stdout=[REDACTED:key]!|stderr=[REDACTED:key]", "The capture of redacted lines: " + Events(lines, runtime));
                Require(runtime.Redactions == 4 && runtime.StreamsAnalyzed && runtime.CaptureComplete && runtime.AnalysisComplete, "The markers of redacted lines: " + runtime.Redactions);

                // Byte records come with the record byte that ended them, the last one without.
                var records = new RecallCollector(new("All", "Head"));
                var (bytes, _) = Redacting("param($e,$r) if ($e.Text -eq 'pw') { $r.Redact('pw','p') }", null, ("StdOutEncoding", "Bytes"), ("StdErrEncoding", "Bytes"), ("RecordDelimiter", null), ("RecordByte", 0), ("OnOutput", null));
                bytes.RecallCollector = records;
                bytes.StreamBlock("stdout", [112, 119, 0, 255, 112, 119, 0, 112]);
                bytes.CompleteStreams();
                byte[] marker = Bytes("[REDACTED:p]");
                IReadOnlyList<RecallEvent> kept = Captured(records, bytes).Events;
                Require(kept.Count == 2 && kept[0].Bytes.SequenceEqual((byte[])[.. marker, 0, 255, .. marker, 0]) && kept[1].Bytes.SequenceEqual((byte[])[112]) && bytes.Redactions == 2, "The capture of redacted byte records: " + kept.Count + " " + bytes.Redactions);

                // Streams without records keep their masked blocks, as text or as bytes, and what a block held back comes at the end.
                var chunks = new RecallCollector(new("All", "Head"));
                var (unframed, _) = Redacting("param($e,$r)", null, ("StdErrEncoding", "Bytes"), ("RecordDelimiter", null), ("OnOutput", null));
                unframed.RecallCollector = chunks;
                unframed.Redact("ab", "short");
                unframed.Redact("abc", "long");
                unframed.StreamBlock("stdout", Bytes("x ab"));
                unframed.StreamBlock("stderr", Bytes("abc ab"));
                unframed.CompleteStreams();
                Require(Events(chunks, unframed) == "stdout=x |stderr=[REDACTED:long] |stdout=[REDACTED:short]|stderr=[REDACTED:short]" && unframed.Redactions == 3 && unframed.CaptureComplete, "The capture of masked blocks: " + Events(chunks, unframed) + " " + unframed.Redactions);

                // Once a callback failed nothing more is kept: the capture holds the records before it and is no complete source.
                var stopped = new RecallCollector(new("All", "Head"));
                var (failed, _) = Redacting("param($e,$r) if ($e.Text -eq 'bad') { throw 'stop' }");
                failed.RecallCollector = stopped;
                failed.StreamBlock("stdout", Bytes("ok\nbad\nlater\n"));
                failed.StreamBlock("stdout", Bytes("more\n"));
                failed.CompleteStreams();
                Require(Events(stopped, failed) == "stdout=ok\n" && !failed.StreamsAnalyzed && !failed.CaptureComplete && !Captured(stopped, failed).SourceComplete, "The capture of a failed analysis: " + Events(stopped, failed));

                // A call that captures nothing keeps nothing, and counts its markers all the same.
                var (bare, _) = Redacting("param($e,$r)");
                bare.Redact("abc", "key");
                bare.StreamBlock("stdout", Bytes("abc\n"));
                bare.CompleteStreams();
                Require(bare.Redactions == 1 && bare.CaptureComplete && bare.Errors.Count == 0, "A redacted call without a capture: " + bare.Redactions);
                var outside = new QuietRuntime { Request = new Hashtable() };
                Require(outside.Redactions is null && outside.CaptureComplete && !outside.StreamsAnalyzed, "A call outside a redaction counts markers or doubts its capture");
            });
            return Task.CompletedTask;
        });

        await run("a live call masks each native block before anything reads it, and a block held back is no event", () =>
        {
            WithRunspace(() =>
            {
                EngineReply Block(string text) => new(new { Data = new { Completed = false, Stream = "stdout", Execution = (object?)null } }, Bytes(text));
                var replies = new Queue<EngineReply>([Block("se"), Block("cret!"), Block("s"), new EngineReply(new { Data = new { Completed = true, Execution = (object?)null } }, [])]);
                var probe = new LogProbe();
                var live = new QuietRuntime
                {
                    InvocationId = "i", Lifecycle = "Running", Data = new List<string>(), Exchange = (_, _) => replies.Dequeue(), Log = new RecordLog(probe), Redaction = new RedactionScope(),
                    Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["OnOutput"] = ScriptBlock.Create("param($e,$r) $r.Data.Add([Text.Encoding]::UTF8.GetString($e.Bytes))") },
                };
                live.Redact("secret", "s");
                Require(live.ReadEvent() is null && !live.Completed && Data(live).Count == 0 && probe.Writes == 0 && probe.Flushes == 0, "A held block was read as an event");
                Require(live.ReadEvent() is PSObject evt && evt.Properties["Bytes"].Value is byte[] masked && Encoding.UTF8.GetString(masked) == "[REDACTED:s]!" && probe.Text == "[REDACTED:s]!" && probe.Flushes == 1, "A masked block: " + probe.Text);
                Require(live.ReadEvent() is null && !live.Completed && live.ReadEvent() is null && live.Completed, "The end of a masked stream");
                live.CompleteStreams();
                Require(Data(live).SequenceEqual(["[REDACTED:s]!", "s"]) && probe.Text == "[REDACTED:s]!s" && live.Errors.Count == 0, "The blocks of a live call: " + string.Join("#", Data(live)));
            });
            return Task.CompletedTask;
        });
    }

    /// <summary>A runtime of two text streams framed in lines, with a redaction callback, an output that notes what it receives and a log probe.</summary>
    /// <param name="redact">Source of the redaction callback.</param>
    /// <param name="parent">Call whose redaction is joined, or null to start one.</param>
    /// <param name="options">Request options that replace the defaults; a null value removes one.</param>
    internal static (QuietRuntime Runtime, LogProbe Log) Redacting(string redact, QuietRuntime? parent = null, params (string Key, object? Value)[] options)
    {
        var probe = new LogProbe();
        var request = new Hashtable
        {
            ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["MaxRecordBytes"] = 64, ["RecordDelimiter"] = "LF",
            ["Redact"] = ScriptBlock.Create(redact), ["OnOutput"] = ScriptBlock.Create(Notes),
        };
        foreach (var (key, value) in options)
        {
            if (value is null) request.Remove(key);
            else request[key] = value;
        }
        var runtime = new QuietRuntime { Request = request, Data = new List<string>(), Log = new RecordLog(probe) };
        runtime.JoinRedaction(parent);
        Require(runtime.RedactCommand(), "A call without a command line was stopped");
        return (runtime, probe);
    }

    /// <summary>What the callbacks of a runtime noted.</summary>
    internal static List<string> Data(QuietRuntime runtime) => (List<string>)runtime.Data!;

    /// <summary>UTF-8 bytes of a text.</summary>
    internal static byte[] Bytes(string text) => Encoding.UTF8.GetBytes(text);

    /// <summary>The message of an invalid-operation failure, or an empty text when the action succeeds.</summary>
    private static string Code(Action action)
    {
        try { action(); return ""; }
        catch (InvalidOperationException error) { return error.Message; }
    }

    /// <summary>Comma-joined code/phase pairs of the runtime errors.</summary>
    internal static string Phases(QuietRuntime runtime) => string.Join(",", runtime.Errors.Select(error => ((Hashtable)error)["Code"] + "/" + ((Hashtable)error)["Phase"]));

    /// <summary>The message of the first runtime error.</summary>
    internal static string Message(QuietRuntime runtime) => runtime.Errors.Count == 0 ? "" : (string)((Hashtable)runtime.Errors[0])["Message"]!;

    /// <summary>Runs an action with a full-language default runspace for script block callbacks.</summary>
    internal static void WithRunspace(Action action)
    {
        Runspace? previous = Runspace.DefaultRunspace;
        InitialSessionState state = InitialSessionState.Create();
        state.LanguageMode = PSLanguageMode.FullLanguage;
        using Runspace runspace = RunspaceFactory.CreateRunspace(state);
        runspace.Open();
        Runspace.DefaultRunspace = runspace;
        try { action(); }
        finally { Runspace.DefaultRunspace = previous; }
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
