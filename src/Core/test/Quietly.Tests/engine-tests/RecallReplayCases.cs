using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Property, fuzz and contract cases for the compiled offline replay (Invoke-QuietRecall and the quiet -RecallId route).</summary>
internal static class RecallReplayCases
{
    /// <summary>Fixed seed retained so any failing generated capture can be replayed deterministically.</summary>
    private const int Seed = 52817;

    private static readonly RecallAnalysisSettings BytesSettings = new("Bytes", "Bytes", null, 1024);

    /// <summary>Runspace of the current run; set once by <see cref="RunAsync"/>.</summary>
    private static Runspace Shell = null!;

    /// <summary>Runs every replay case.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace exposing the compiled cmdlets under test.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        Shell = runspace;
        await run("replay conserves every retained byte, event and stream (seeded property)", () =>
        {
            var random = new Random(Seed);
            string[] streams = ["stdout", "stderr", "terminal"];
            for (int round = 0; round < 64; round++)
            {
                var collector = new RecallCollector(new("All", "Head"));
                long total = 0;
                var perStream = streams.ToDictionary(stream => stream, _ => 0L);
                for (int chunk = random.Next(1, 12); chunk > 0; chunk--)
                {
                    string stream = streams[random.Next(streams.Length)];
                    byte[] bytes = new byte[random.Next(1, 40)];
                    random.NextBytes(bytes);
                    collector.Append(stream, bytes);
                    total += bytes.Length;
                    perStream[stream] += bytes.Length;
                }
                RecallCapture capture = collector.Snapshot(true, BytesSettings);
                object result = Replay(runspace, "param($c) Invoke-QuietRecall $c -Data @{stdout=0L;stderr=0L;terminal=0L} -OnOutput {param($e,$r) $r.Data[$e.Stream]+=$e.ByteCount}", capture);
                var data = (IDictionary)QuietRuntime.Unwrap(Member(result, "Data"))!;
                Require(streams.All(stream => Convert.ToInt64(data[stream]) == perStream[stream]), "ReplayStreamBytesLost: seed " + Seed + " round " + round);
                object? cursor = Member(result, "Cursor");
                Require(Convert.ToInt64(Member(cursor!, "Bytes")) == total && total == capture.ReceivedBytes, "ReplayCursorBytes: seed " + Seed + " round " + round);
                Require(Convert.ToInt64(Member(cursor!, "Events")) == capture.Events.Count, "ReplayCursorEvents: seed " + Seed + " round " + round);
                Require((string?)Member(result, "Outcome") == "Success" && Script("param($r) $r.Execution.Kind", result) == "Recall", "ReplayEnvelope");
                Require(Script("param($r) $r.Completeness.Source -and $r.Completeness.Analysis", result) == "True", "ReplayCompleteness");
            }
            return Task.CompletedTask;
        });

        await run("replay refuses partial evidence and missing callbacks, and reports omissions when allowed", () =>
        {
            var collector = new RecallCollector(new("1", "Head"));
            collector.Append("stdout", [1, 2]);
            RecallCapture partial = collector.Snapshot(true, BytesSettings);
            Expect("PartialRecallRequiresAllowPartial", "param($c) $null=Invoke-QuietRecall $c -OnOutput {}", partial);
            Expect("RecallAnalysisCallbackRequired", "param($c) $null=Invoke-QuietRecall $c", Capture(("stdout", [1])));
            object result = Replay(runspace, "param($c) Invoke-QuietRecall $c -AllowPartial -OnOutput {}", partial);
            Require(Script("param($r) $r.Truncation.Applied", result) == "True" && Script("param($r) $r.Truncation.Reasons[0]", result) == "RecallRangesOmitted", "ReplayTruncationMissing");
            Require(Script("param($r) $r.Completeness.Source", result) == "False", "ReplayPartialSourceComplete");
            var unfinished = new RecallCollector(new("All", "Head"));
            unfinished.Append("stdout", [1]);
            object unsourced = Replay(runspace, "param($c) Invoke-QuietRecall $c -OnOutput {}", unfinished.Snapshot(false, BytesSettings));
            Require(Script("param($r) $r.Completeness.Source", unsourced) == "False" && Script("param($r) $r.Completeness.Analysis", unsourced) == "False", "An unfinished source replayed as complete");
            Require(Script("param($r) $r.Truncation.Applied", Replay(runspace, "param($c) Invoke-QuietRecall $c -OnOutput {}", Capture(("stdout", [1])))) == "False", "ReplayCompleteTruncated");
            return Task.CompletedTask;
        });

        await run("replay resets framing at a gap and exposes the gap to the analysis", () =>
        {
            var collector = new RecallCollector(new("5", "HeadAndTail"));
            collector.Append("stdout", Encoding.UTF8.GetBytes("abXXcd" + (char)0));
            RecallCapture capture = collector.Snapshot(true, new("Utf8", "Utf8", null, 100, 0));
            Require(capture.OmittedBytes > 0, "ReplayFixtureHasNoGap");
            object result = Replay(runspace, "param($c) Invoke-QuietRecall $c -AllowPartial -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r) if($r.CurrentRecallGap){$r.Data.Add('gap:'+$r.CurrentRecallGap.ByteCount)}}", capture);
            string joined = string.Join("|", ((IEnumerable)QuietRuntime.Unwrap(Member(result, "Data"))!).Cast<object>().Select(item => QuietRuntime.Unwrap(item)));
            Require(joined.Contains("gap:" + capture.OmittedBytes, StringComparison.Ordinal), "ReplayGapNotExposed: " + joined);
            object framed = Replay(runspace, "param($c) Invoke-QuietRecall $c -AllowPartial -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r)$r.Data.Add($e.Text)}", capture);
            string records = string.Join("|", ((IEnumerable)QuietRuntime.Unwrap(Member(framed, "Data"))!).Cast<object>().Select(item => QuietRuntime.Unwrap(item)));
            Require(records == "d", "Separated fragments became a fabricated record: " + records);
            // A missing tail must never flush the unterminated fragment as if it were a complete record.
            var head = new RecallCollector(new("6", "Head"));
            head.Append("stdout", Encoding.UTF8.GetBytes("one\ntwo\n"));
            object truncated = Replay(runspace, "param($c) Invoke-QuietRecall $c -AllowPartial -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r)$r.Data.Add($e.Text)}", head.Snapshot(true, new("Utf8", "Utf8", "\n", 100)));
            string kept = string.Join("|", ((IEnumerable)QuietRuntime.Unwrap(Member(truncated, "Data"))!).Cast<object>().Select(item => QuietRuntime.Unwrap(item)));
            Require(kept == "one", "Unterminated tail fragment was flushed as a record: " + kept);
            return Task.CompletedTask;
        });

        await run("replay overrides modes, delimiter and framing budget independently of the captured settings", () =>
        {
            RecallCapture text = Capture(new RecallAnalysisSettings("Utf8", "Utf8", "\n", 100), ("stdout", Encoding.UTF8.GetBytes("one\ntwo\n")));
            string Records(string options) => string.Join("|", ((IEnumerable)QuietRuntime.Unwrap(Member(Replay(runspace, "param($c) Invoke-QuietRecall $c " + options + " -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r)$r.Data.Add([string]$e.Text)}", text), "Data"))!).Cast<object>().Select(item => QuietRuntime.Unwrap(item)));
            Require(Records("") == "one|two", "ReplayCapturedDelimiter");
            Require(Records("-RecordDelimiter $null") == "one\ntwo\n", "ReplayDelimiterNotCleared");
            Require(Records("-RecordDelimiter ''") == "one\ntwo\n", "ReplayEmptyDelimiterNotCleared");
            Require(Script("param($c) $r=Invoke-QuietRecall $c -StdOutEncoding Bytes -Data @{N=0L} -OnOutput {param($e,$r)$r.Data.N+=$e.ByteCount}; $r.Data.N", Capture(("stdout", [1, 2, 3]))) == "3", "ReplayModeOverride");
            object failed = Replay(runspace, "param($c) Invoke-QuietRecall $c -MaxRecordBytes 3 -OnOutput {}", Capture(new RecallAnalysisSettings("Utf8", "Utf8", "\n", 100), ("stdout", Encoding.UTF8.GetBytes("aaaaaaaa\n"))));
            Require((string?)Member(failed, "Outcome") == "Failed" && Script("param($r) $r.Error[0].Code", failed) == "DecodeOrFramingFailed", "ReplayFramingBudgetIgnored");
            ExpectBinding("MaxRecordBytes", "param($c) $null=Invoke-QuietRecall $c -MaxRecordBytes 0 -OnOutput {}", Capture(("stdout", [1])));
            ExpectBinding("StdOutEncoding", "param($c) $null=Invoke-QuietRecall $c -StdOutEncoding Other -OnOutput {}", Capture(("stdout", [1])));
            foreach (string option in new[] { "Encoding", "StdOutEncoding", "StdErrEncoding" }) ExpectBinding(option, "param($c) $null=Invoke-QuietRecall $c -" + option + " Text -OnOutput {}", Capture(("stdout", [1])));
            // "A" then "é" in UTF-16, captured as bytes: the option of one stream wins over -Encoding, in any case.
            RecallCapture wide = Capture(("stdout", [0x41, 0]), ("stderr", [0xE9, 0]));
            foreach (var (options, expected) in new[] { ("-Encoding utf16", "Text:A,Text:é"), ("-Encoding Utf16 -StdErrEncoding bytes", "Text:A,Bytes:"), ("-Encoding Bytes -StdOutEncoding UTF16", "Text:A,Bytes:"), ("-StdErrEncoding Utf16", "Bytes:,Text:é"), ("", "Bytes:,Bytes:") })
            {
                object kinds = Replay(runspace, "param($c) Invoke-QuietRecall $c " + options + " -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r) $r.Data.Add($e.Kind + ':' + $e.Text)} -OnComplete {param($r) $r.Data -join ','}", wide);
                Require(Script("param($r) $r.Data", kinds) == expected, "Replay with [" + options + "]: " + Script("param($r) $r.Data", kinds));
            }
            return Task.CompletedTask;
        });

        await run("replay frames as the capture was framed, by line ending or record byte, unless the caller overrides it", () =>
        {
            const string texts = " -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r)$r.Data.Add([string]$e.Text)}";
            const string bytes = " -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r)$r.Data.Add(($e.Bytes -join ','))}";
            string Records(RecallCapture capture, string options) => string.Join("|", ((IEnumerable)QuietRuntime.Unwrap(Member(Replay(runspace, "param($c) Invoke-QuietRecall $c " + options, capture), "Data"))!).Cast<object>().Select(item => QuietRuntime.Unwrap(item)));
            RecallCapture Text(string? delimiter, int? recordByte, string content) => Capture(new RecallAnalysisSettings("Utf8", "Utf8", delimiter, 100, recordByte), ("stdout", Encoding.UTF8.GetBytes(content)));
            RecallCapture Bytes(int? recordByte, int maximum, params byte[] content) => Capture(new RecallAnalysisSettings("Bytes", "Bytes", null, maximum, recordByte), ("stdout", content));

            Require(Records(Text("\n", null, "one\r\ntwo\nlast"), texts) == "one|two|last", "A line feed capture kept a carriage return or lost a line");
            Require(Records(Text("\r\n", null, "one\r\ntwo\nthree\r\n"), texts) == "one|two\nthree", "A strict CRLF capture split on a lone line feed");
            Require(Records(Text(null, 0, "a\r\0b\0"), texts) == "a\r|b", "A record byte capture was not split on its byte");
            Require(Records(Bytes(0, 100, 1, 0, 2, 3, 0, 4), bytes) == "1|2,3|4", "Byte records were not framed or their rest was lost");
            Require(Records(Bytes(200, 100, 1, 200, 2, 200), bytes) == "1|2", "A byte above 127 did not frame byte streams");
            Require(Records(Bytes(null, 100, 1, 0, 2), bytes) == "1,0,2", "An unframed byte capture was framed");

            Require(Records(Text("\n", null, "x\0y\nz"), "-RecordByte 0" + texts) == "x|y\nz", "A record byte override kept the line framing");
            Require(Records(Text("\n", null, "one\ntwo\r\n"), "-RecordDelimiter CRLF" + texts) == "one\ntwo", "A delimiter override kept the captured one");
            Require(Records(Text(null, 0, "a\0b\n"), "-RecordDelimiter lf" + texts) == "a\0b", "A delimiter override kept the captured record byte");
            Require(Records(Text(null, 0, "a\0b"), "-RecordDelimiter $null" + texts) == "a\0b", "A null delimiter did not clear the captured record byte");
            Require(Records(Text("\n", null, "a\0b\n"), "-RecordDelimiter $null -RecordByte 0" + texts) == "a|b\n", "A null delimiter refused the record byte given with it");
            Require(Records(Bytes(0, 100, 1, 0, 2), "-StdOutEncoding Bytes -StdErrEncoding Bytes -RecordByte 200" + bytes) == "1,0,2", "A high record byte override was not applied");

            // An older capture can hold any delimiter text: it replays only once the caller says how to frame it.
            RecallCapture legacy = Text(";", null, "a;b");
            Expect("RecallRecordDelimiterUnsupported", "param($c) $null=Invoke-QuietRecall $c -OnOutput {}", legacy);
            Require(Records(legacy, "-RecordByte 59" + texts) == "a|b" && Records(legacy, "-RecordDelimiter LF" + texts) == "a;b" && Records(legacy, "-RecordDelimiter ''" + texts) == "a;b", "An older capture did not replay with an explicit framing");

            Expect("InvalidRecordDelimiter", "param($c) $null=Invoke-QuietRecall $c -RecordDelimiter ';' -OnOutput {}", Text("\n", null, "a"));
            Expect("RecordFramingConflict", "param($c) $null=Invoke-QuietRecall $c -RecordDelimiter LF -RecordByte 0 -OnOutput {}", Text("\n", null, "a"));
            Expect("RecordByteRequiresBytesMode", "param($c) $null=Invoke-QuietRecall $c -RecordByte 128 -OnOutput {}", Text("\n", null, "a"));
            Expect("RecordByteRequiresBytesMode", "param($c) $null=Invoke-QuietRecall $c -StdOutEncoding Utf8 -OnOutput {}", Bytes(200, 100, 1));
            Expect("RecordByteRequiresBytesMode", "param($c) $null=Invoke-QuietRecall $c -StdErrEncoding Utf8 -OnOutput {}", Bytes(200, 100, 1));
            Require(Records(Text("\n", null, "a\u007fb"), "-RecordByte 127" + texts) == "a|b", "The highest byte of a text stream was refused");
            ExpectBinding("RecordByte", "param($c) $null=Invoke-QuietRecall $c -RecordByte 256 -OnOutput {}", Bytes(0, 100, 1));

            object oversized = Replay(runspace, "param($c) Invoke-QuietRecall $c -OnOutput {}", Bytes(0, 2, 1, 2, 3, 0));
            Require((string?)Member(oversized, "Outcome") == "Failed" && Script("param($r) $r.Error[0].Code + ':' + $r.Error[0].Message", oversized) == "DecodeOrFramingFailed:GitRecordTooLarge", "A byte record over the limit was accepted");

            // A gap drops the unfinished byte record too: its two halves never met.
            var events = new[] { new RecallEvent(1, "stdout", 0, 0, [1, 2]), new RecallEvent(2, "stdout", 10, 10, [3, 0]) };
            var gapped = new RecallCapture(Guid.NewGuid().ToString("N"), events, 12, true, new RecallAnalysisSettings("Bytes", "Bytes", null, 100, 0));
            Require(Records(gapped, "-AllowPartial" + bytes) == "3", "Byte framing joined the two sides of a gap");
            return Task.CompletedTask;
        });

        await run("replay forbids native effects and always restores the recall depth", () =>
        {
            RecallCapture capture = Capture(("stdout", [1, 2]));
            object blocked = Replay(runspace, "param($c) Invoke-QuietRecall $c -OnOutput {param($e,$r) $r.WriteText('must not execute')}", capture);
            Require((string?)Member(blocked, "Outcome") == "Failed" && Script("param($r) $r.Error[0].Code + ':' + $r.Error[0].Message", blocked).Contains("ProcessInputUnavailableDuringRecall", StringComparison.Ordinal), "ReplayInputAllowed");
            Require(QuietCallState.RecallDepth == 0, "ReplayDepthLeaked after callback failure");
            Require(Script("param($r) [string]$r.Completeness.Source + ',' + $r.Completeness.Analysis", blocked) == "True,False", "A failed callback left the analysis complete: " + Script("param($r) [string]$r.Completeness.Source + ',' + $r.Completeness.Analysis", blocked));
            object nested = Replay(runspace, "param($c) Invoke-QuietRecall $c -OnOutput {param($e,$r) $null=Invoke-QuietCall @{FilePath='x';ArgumentList=@()}}", capture);
            Require(Script("param($r) $r.Error[0].Message", nested).Contains("NativeExecutionUnavailableDuringRecall", StringComparison.Ordinal), "ReplayNativeAllowed");
            Require(QuietCallState.RecallDepth == 0, "ReplayDepthLeaked after nested call");
            Expect("RecallCaptureRequired", "$null=Invoke-QuietRecall 42 -OnOutput {}");
            DeliveryCmdletCases.ExpectReported(runspace, typeof(InvokeQuietRecallCommand), "$null=Invoke-QuietRecall 42 -OnOutput {}");
            Require(QuietCallState.RecallDepth == 0, "ReplayDepthLeaked after rejection");
            return Task.CompletedTask;
        });

        await run("replay reports declared ignored sequences sorted and keeps the projection for delivery", () =>
        {
            RecallCapture capture = Capture(("stdout", [1]), ("stderr", [2]), ("stdout", [3]));
            object ignored = Replay(runspace, "param($c) Invoke-QuietRecall $c -OnOutput {param($e,$r) $r.MarkIgnored()}", capture);
            Require(Script("param($r) ($r.Cursor.DeclaredIgnoredSequences -join ',')", ignored) == "1,2,3", "ReplayIgnoredSequences");
            object projected = Replay(runspace, "param($c) Invoke-QuietRecall $c -OnComplete {2} -Projection {param($data,$budget)@{Value=$data+7}}", capture);
            string json = Script("param($r) Out-QuietResult $r", projected);
            using var document = System.Text.Json.JsonDocument.Parse(json);
            Require(document.RootElement.GetProperty("Data").GetProperty("Value").GetInt32() == 9, "Replay projection was discarded");
            return Task.CompletedTask;
        });

        await run("saved replay opens durable identities and routes quiet -RecallId offline", async () =>
        {
            string root = Path.Combine(Path.GetTempPath(), "quietly-replay-" + Guid.NewGuid().ToString("N"));
            try
            {
                var writer = await RecallStore.CreateAsync(root, null, BytesSettings);
                await writer.AppendAsync("stdout", [1, 2, 3]);
                RecallCapture saved = await writer.CompleteAsync(true, new RecallSourceStatus("Success", 0, "Observed"));
                await writer.DisposeAsync();
                object direct = Replay(runspace, "param($i,$r) Invoke-QuietRecall -RecallId $i -RecallRoot $r -Data @{N=0L} -OnOutput {param($e,$x)$x.Data.N+=$e.ByteCount}", saved.RecallId, root);
                Require(Script("param($r) $r.Data.N", direct) == "3" && Script("param($r) $r.Execution.Original.Outcome", direct) == "Success", "ReplayDurableId");
                var request = new Hashtable(StringComparer.OrdinalIgnoreCase)
                {
                    ["RecallId"] = saved.RecallId, ["RecallRoot"] = root, ["AsObject"] = true,
                    ["ReplayOptions"] = new Hashtable(StringComparer.OrdinalIgnoreCase) { ["OnComplete"] = ScriptBlock.Create("42") },
                };
                object routed = Replay(runspace, "param($q) Invoke-QuietCall $q", request);
                Require(Script("param($r) $r.Data", routed) == "42" && Script("param($r) $null -eq $r.Execution.Native", routed) == "True" &&Script("param($r) $r.Internal.Offline", routed) == "True","Replay did not use the offline route");
                request["AsObject"] = false;
                request["MaxItems"] = 20; request["MaxOutputBytes"] = 4096; request["Tokenizer"] = "off";
                string delivered = Script("param($q) Invoke-QuietCall $q", request);
                using (var document = System.Text.Json.JsonDocument.Parse(delivered)) Require(document.RootElement.GetProperty("Data").GetInt32() == 42, "Replay delivery lost the data");
                Expect("InvalidRecallId", "param($r) $null=Invoke-QuietRecall -RecallId 'not-an-id' -RecallRoot $r -OnOutput {}", root);
                // Without options the route replays from the configured root and still needs an analysis callback.
                var configuration = QuietSession.Configuration ?? throw new Exception("The session configuration is not loaded");
                object? configuredRoot = configuration.Values["recall.root"];
                configuration.Values["recall.root"] = root;
                try { Expect("RecallAnalysisCallbackRequired", "param($i) $null = Invoke-QuietCall @{RecallId=$i;AsObject=$true}", saved.RecallId); }
                finally { configuration.Values["recall.root"] = configuredRoot; }
            }
            finally { if (Directory.Exists(root)) Directory.Delete(root, true); }
        });

        await run("replay forwards stream options through a native wrapper and reports a journal that fails mid-read", async () =>
        {
            string root = Path.Combine(Path.GetTempPath(), "quietly-replay-" + Guid.NewGuid().ToString("N"));
            try
            {
                var writer = await RecallStore.CreateAsync(root, null, BytesSettings);
                await writer.AppendAsync("stdout", "ab"u8.ToArray());
                await writer.AppendAsync("stderr", "c"u8.ToArray());
                RecallCapture saved = await writer.CompleteAsync(true, new RecallSourceStatus("Success", 0, "Observed"));
                await writer.DisposeAsync();
                var wrapper = new PSObject();
                wrapper.Properties.Add(new PSNoteProperty("Recall", saved));
                object forwarded = Replay(runspace, "param($c) Invoke-QuietRecall $c -StdOutEncoding Utf8 -StdErrEncoding Utf8 -RecordDelimiter LF -OnStdOut {param($e,$r) $r.Data.Add('o:' + $e.Text)} -OnStdErr {param($e,$r) $r.Data.Add('e:' + $e.Text)} -Data ([Collections.Generic.List[string]]::new()) -OnComplete {param($r) $r.Data -join ','}", wrapper);
                Require(Script("param($r) $r.Data", forwarded) == "o:ab,e:c" && Script("param($r) $r.Execution.Original.Outcome", forwarded) == "Success", "Forwarded options: " + Script("param($r) $r.Data", forwarded));
                string journal = Path.Combine(saved.StoragePath!, "events.bin");
                byte[] bytes = File.ReadAllBytes(journal);
                bytes[^1] ^= 0xFF;
                File.WriteAllBytes(journal, bytes);
                RecallCapture damaged = await RecallStore.OpenAsync(root, saved.RecallId);
                object failed = Replay(runspace, "param($c) Invoke-QuietRecall $c -Data 0 -OnOutput {} -OnComplete {param($r) $r.Data + 1}", damaged);
                Require(Script("param($r) ($r.Error | ForEach-Object Code) -join ','", failed) == "RecallReadFailed" && Script("param($r) $r.Data", failed) == "1", "A failed read did not complete once: " + Script("param($r) ($r.Error | ForEach-Object Code) -join ','", failed));
                Require(Script("param($r) $e = $r.Error[0]; ($r.Outcome -eq 'Failed') -and ($e.Phase -eq 'Recall') -and ($e.Message.Length -gt 0) -and ($r.Completeness.Source -eq $false) -and ($r.Completeness.Analysis -eq $false)", failed) == "True", "A failed read: " + Script("param($r) $r.Outcome + ' ' + $r.Error[0].Phase + ' ' + $r.Completeness.Source", failed));
                object early = Replay(runspace, "param($c) Invoke-QuietRecall $c -Data 0 -OnOutput {param($e,$r) $r.CompleteAnalysis()} -OnComplete {param($r) 5}", damaged);
                Require(Script("param($r) ($r.Error | ForEach-Object Code) -join ','", early) == "RecallReadFailed" && Script("param($r) $r.Data", early) == "5", "A completed analysis ran again after a failed read: " + Script("param($r) ($r.Error | ForEach-Object Code) -join ','", early));
            }
            finally { if (Directory.Exists(root)) Directory.Delete(root, true); }
        });

        await run("a replay result carries its execution, request, measurement, cursor, internal fields, recall and result methods", () =>
        {
            RecallCapture capture = Capture(("stdout", [1, 2]), ("stderr", [3]));
            var state = new Hashtable { ["k"] = 1 };
            object result = Replay(runspace, "param($c, $s) Invoke-QuietRecall $c -Data 5 -State $s -RecordDelimiter crlf -OnOutput {}", capture, state);
            string Holds(string condition) => Script("param($r, $c, $s) [bool]$(" + condition + ")", result, capture, state);
            Require(Holds("$r.SchemaVersion -eq 1 -and $r.Summary -eq 'Retained native output reanalyzed locally.' -and $r.Outcome -eq 'Success' -and $r.Data -eq 5 -and $null -eq $r.RequestedExitCode") == "True", "Result fields");
            Require(Holds("$e = $r.Execution; $e.State -eq 'Finalized' -and $e.Kind -eq 'Recall' -and $e.ElapsedMs -is [double] -and $e.ContainsKey('Native') -and $null -eq $e.Native -and $e.ContainsKey('Original')") == "True", "Execution fields");
            Require(Holds("$q = $r.Internal.Request; $q.AsObject -eq $true -and $q.Data -eq 5 -and [object]::ReferenceEquals($q.State, $s) -and $q.StdOutEncoding -eq 'Bytes' -and $q.StdErrEncoding -eq 'Bytes' -and $q.MaxItems -eq 20 -and $q.MaxOutputBytes -eq 4096 -and $q.RecordDelimiter -ceq 'CRLF' -and !$q.ContainsKey('RecordByte')") == "True", "Request fields");
            Require(Holds("$m = $r.Measurement; $m.Status -eq 'LocalAnalysis' -and $null -ne $m.Allocation -and (@('OutputBytes','OutputTokens','ReductionBytes','StorageError') | Where-Object { $m.PSObject.Properties[$_] -and $null -eq $m.$_ }).Count -eq 4") == "True", "Measurement fields");
            Require(Holds("$r.Truncation.Applied -eq $false -and $r.Truncation.Reasons.Count -eq 0 -and $r.Cursor.Events -eq 2 -and $r.Cursor.Bytes -eq 3") == "True", "Truncation and cursor");
            Require(Holds("$i = $r.Internal; $i.Administrative -eq $true -and $i.Offline -eq $true -and $i.Sources.Count -eq 0 -and $i.Contains('Sources')") == "True", "Internal fields");
            Require(Holds("$r.Recall.CaptureId -eq $c.CaptureId") == "True", "The replayed capture is not the result's recall");
            Require(Script("param($r) $global:quietBranch = 'none'; $null = $r.OnSuccess({ $global:quietBranch = 'success' }); $global:quietBranch", result) == "success", "The result methods are missing");
            // A wrapped native result passes its own execution as the original one.
            var wrapper = new PSObject();
            wrapper.Properties.Add(new PSNoteProperty("Recall", capture));
            wrapper.Properties.Add(new PSNoteProperty("Execution", new Hashtable { ["Outcome"] = "Wrapped" }));
            Require(Script("param($w) (Invoke-QuietRecall $w -OnOutput {}).Execution.Original.Outcome", wrapper) == "Wrapped", "The wrapped execution was not the original");
            return Task.CompletedTask;
        });

        await run("a replay runs several handlers of each kind in order and chains its completion handlers", () =>
        {
            RecallCapture capture = Capture(("stdout", [1, 2]), ("stderr", [3]));
            const string log = "{param($e,$r) $r.State.Log += ";
            object result = Replay(runspace, "param($c) Invoke-QuietRecall $c -State @{Log=''} -Data 1 -OnOutput " + log + "'a'}," + log + "'b'} -OnStdOut " + log + "'c'}," + log + "'d'} -OnStdErr " + log + "'e'}," + log
                + "'f'} -OnComplete {param($r) $r.Data + 1},{param($r) $r.State.Log + $r.Data}", capture);
            Require(Script("param($r) $r.Outcome + ':' + $r.Data", result) == "Success:abcdabef2", "Several replay handlers: " + Script("param($r) $r.Outcome + ':' + $r.Data", result));
            return Task.CompletedTask;
        });

        await run("a replay with a stream handler reads the lines a live call reads, and an explicit empty delimiter cannot undo them", () =>
        {
            RecallCapture capture = Capture(new RecallAnalysisSettings("Utf8", "Utf8", null, 64), ("stdout", "a\r"u8.ToArray()), ("stdout", "\nb"u8.ToArray()));
            const string join = " -Data ([Collections.Generic.List[string]]::new()) -OnComplete {param($r) $r.Data -join '|'}";
            foreach (var (options, expected) in new[] { ("-OnStdOut {param($e,$r) $r.Data.Add($e.Text)}", "a|b"), ("-RecordDelimiter '' -OnStdOut {param($e,$r) $r.Data.Add($e.Text)}", "a|b"), ("-OnOutput {param($e,$r) $r.Data.Add($e.Text.Trim())}", "a|b"), ("-RecordDelimiter LF -OnStdOut {param($e,$r) $r.Data.Add([string]$e.Text.Length)}", "1|1") })
            {
                object result = Replay(runspace, "param($c) Invoke-QuietRecall $c " + options + join, capture);
                Require(Script("param($r) $r.Data", result) == expected, options + ": " + Script("param($r) $r.Data", result));
            }
            return Task.CompletedTask;
        });

        await run("replay drops the decoders at a gap, so framing restarts on the next retained byte", () =>
        {
            var events = new[] { new RecallEvent(1, "stdout", 0, 0, Encoding.ASCII.GetBytes("one\ntw")), new RecallEvent(2, "stdout", 10, 10, Encoding.ASCII.GetBytes("o\n")) };
            var capture = new RecallCapture(Guid.NewGuid().ToString("N"), events, 12, true, new RecallAnalysisSettings("Utf8", "Utf8", "\n", 100));
            object framed = Replay(runspace, "param($c) Invoke-QuietRecall $c -AllowPartial -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($e,$r)$r.Data.Add($e.Text)}", capture);
            string records = string.Join("|", ((IEnumerable)QuietRuntime.Unwrap(Member(framed, "Data"))!).Cast<object>().Select(item => QuietRuntime.Unwrap(item)));
            Require(records == "one|o" && (string?)Member(framed, "Outcome") == "Success", "Framing after a gap: " + records + " " + Member(framed, "Outcome"));
            return Task.CompletedTask;
        });

        await run("replay option parsing rejects malformed values with stable codes (fuzz)", () =>
        {
            foreach (object? size in new object?[] { 0, -1, 2147483648L, "x", "1.5", long.MinValue })
                ExpectRejected(new Hashtable { ["MaxRecordBytes"] = size }, "RecallMaxRecordBytesInvalid");
            foreach (string name in new[] { "OnOutput", "OnStdOut", "OnStdErr", "OnComplete", "Projection" }) ExpectRejected(new Hashtable { [name] = "not a block" }, "CallbackMustBeScriptBlock");
            foreach (string name in new[] { "OnOutput", "OnStdOut", "OnStdErr", "OnComplete" }) ExpectRejected(new Hashtable { [name] = Array.Empty<object>() }, "CallbackMustBeScriptBlock");
            foreach (string name in new[] { "Encoding", "StdOutEncoding", "StdErrEncoding" })
                foreach (object value in new object[] { "Binary", "Text", "", 8 }) ExpectRejected(new Hashtable { [name] = value }, "RecallModeInvalid");
            ExpectRejected(new Hashtable { ["State"] = new object[] { 1 } }, "RecallStateMustBeHashtable");
            RecallReplayOptions parsed = RecallReplayOptions.Parse(new Hashtable { ["StdOutEncoding"] = "bytes", ["RecordDelimiter"] = null, ["MaxRecordBytes"] = 7L, ["AllowPartial"] = true });
            Require(parsed.StdOutEncoding == "Bytes" && parsed.RecordDelimiterBound && parsed.RecordDelimiter is null && parsed.MaxRecordBytes == 7 && parsed.AllowPartial, "ReplayOptionsParsed");
            Require(!RecallReplayOptions.Parse(new Hashtable()).RecordDelimiterBound && !RecallReplayOptions.Parse(new Hashtable()).AllowPartial, "ReplayDefaultsBound");
            var state = new Hashtable { ["a"] = 1 };
            RecallReplayOptions given = RecallReplayOptions.Parse(new Hashtable { ["Data"] = 3, ["State"] = state, ["RecordDelimiter"] = "CRLF", ["AllowPartial"] = false });
            Require(Equals(given.Data, 3) && ReferenceEquals(given.State, state) && given.RecordDelimiter == "CRLF" && given.RecordByte is null && !given.AllowPartial, "ReplayOptionsGiven");
            Require(RecallReplayOptions.Parse(new Hashtable { ["RecordByte"] = PSObject.AsPSObject(0) }).RecordByte == 0 && RecallReplayOptions.Parse(new Hashtable { ["RecordByte"] = "255" }).RecordByte == 255, "ReplayRecordByteParsed");
            foreach (object value in new object[] { 256, -1, "x", 1.5 }) ExpectRejected(new Hashtable { ["RecordByte"] = value }, "InvalidRecordByte");
            ScriptBlock block = ScriptBlock.Create("1");
            RecallReplayOptions streams = RecallReplayOptions.Parse(new Hashtable { ["OnStdOut"] = block, ["OnStdErr"] = block, ["Encoding"] = "bytes", ["StdErrEncoding"] = "utf16", ["MaxRecordBytes"] = 1, ["Projection"] = block });
            Require(streams.OnStdOut!.Single() == block && streams.OnStdErr!.Single() == block && streams.OnOutput is null && streams.OnComplete is null && streams.StdOutEncoding == "Bytes" && streams.StdErrEncoding == "Utf16" && streams.MaxRecordBytes == 1 && streams.Data is null && streams.Projection == block, "ReplayStreamOptionsParsed");
            RecallReplayOptions mirrored = RecallReplayOptions.Parse(new Hashtable { ["Encoding"] = "utf16", ["StdOutEncoding"] = "bytes" });
            Require(mirrored.StdOutEncoding == "Bytes" && mirrored.StdErrEncoding == "Utf16", "The option of one stream did not win over -Encoding");
            Require(RecallReplayOptions.Parse(new Hashtable { ["MaxRecordBytes"] = (long)int.MaxValue }).MaxRecordBytes == int.MaxValue, "The largest framing budget was refused");
            return Task.CompletedTask;
        });
    }

    /// <summary>Builds a complete capture from (stream, bytes) chunks.</summary>
    private static RecallCapture Capture(params (string Stream, byte[] Bytes)[] chunks) => Capture(BytesSettings, chunks);

    private static RecallCapture Capture(RecallAnalysisSettings settings, params (string Stream, byte[] Bytes)[] chunks)
    {
        var collector = new RecallCollector(new("All", "Head"));
        foreach (var (stream, bytes) in chunks) collector.Append(stream, bytes);
        return collector.Snapshot(true, settings);
    }

    /// <summary>Runs a script and returns its single output object.</summary>
    private static object Replay(Runspace runspace, string script, params object[] arguments) => DeliveryCmdletCases.Script(runspace, script, arguments).Single();

    /// <summary>Runs a script and returns the string form of its single output.</summary>
    private static string Script(string script, params object[] arguments) =>
        Convert.ToString(QuietRuntime.Unwrap(DeliveryCmdletCases.Script(Shell, script, arguments).Single()), System.Globalization.CultureInfo.InvariantCulture) ?? "";

    /// <summary>Requires a parameter binding failure that names the parameter.</summary>
    private static void ExpectBinding(string parameter, string script, params object[] arguments)
    {
        try { DeliveryCmdletCases.Script(Shell, script, arguments); }
        catch (Exception error) when (error.ToString().Contains(parameter, StringComparison.Ordinal)) { return; }
        throw new InvalidOperationException(script + " was accepted although " + parameter + " is invalid");
    }

    /// <summary>Requires a terminating error whose innermost message starts with the code.</summary>
    private static void Expect(string code, string script, params object[] arguments) => DeliveryCmdletCases.Expect(Shell, code, script, arguments);

    private static object Member(object container, string name) => DeliveryCmdletCases.Member(container, name)!;

    private static void ExpectRejected(Hashtable values, string code)
    {
        try { RecallReplayOptions.Parse(values); }
        catch (InvalidOperationException error) when (error.Message.StartsWith(code, StringComparison.Ordinal)) { return; }
        throw new InvalidOperationException("Replay option was accepted instead of " + code);
    }

    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
