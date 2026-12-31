using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Quietly;
using Quietly.Cmdlets;

/// <summary>The invocation runtime against a scripted engine exchange: input backpressure, exits, recall cursors, failed writes and callbacks.</summary>
internal static class RuntimeUnitCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("runtime input waits for room, stops at a closed input or an exited process, and needs an engine", () =>
        {
            var (closed, _) = Scripted([Reply(new { Accepted = false, Closed = true })]);
            Require(Code(() => closed.WriteBytes([1])) == "InputAlreadyClosed", "A closed input was retried");
            var (exited, exitedSent) = Scripted([Reply(new { Accepted = false, Closed = false }), Reply(new { Completed = true, Execution = (object?)null })]);
            exited.Lifecycle = "Running";
            Require(Code(() => exited.WriteBytes([1])) == "InputProcessExited" && string.Join(",", exitedSent) == "input,next" && exited.Lifecycle == "Draining", "An exited process kept the input waiting: " + string.Join(",", exitedSent));
            Require(exited.ReadEvent() is null && exitedSent.Count == 2, "A completed runtime read again");
            var (waiting, waitingSent) = Scripted([Reply(new { Accepted = false, Closed = false }), Reply(new { Completed = false, Execution = (object?)null }), Reply(new { Accepted = true, Closed = false })]);
            waiting.WriteBytes([1]);
            Require(string.Join(",", waitingSent) == "input,next,input", "A full input was not retried after a read: " + string.Join(",", waitingSent));
            Require(Code(() => new QuietRuntime().ReadEvent()) == "EngineUnavailable", "A runtime without an engine sent a request");
            return Task.CompletedTask;
        });

        await run("runtime exit is ignored only while a completed native call drains", () =>
        {
            var (draining, drainingSent) = Scripted([]);
            draining.NativeStarted = true; draining.Completed = true; draining.Lifecycle = "Draining";
            draining.Exit(3);
            Require(drainingSent.Count == 0, "A draining call sent an exit");
            foreach (var (started, completed, lifecycle) in new[] { (true, true, "Completing"), (false, false, "Created"), (true, false, "Running"), (true, false, "Draining"), (false, true, "Draining") })
            {
                var (runtime, sent) = Scripted([Reply(new { })]);
                runtime.NativeStarted = started; runtime.Completed = completed; runtime.Lifecycle = lifecycle;
                string code = Code(() => runtime.Exit(3));
                Require(started && !completed ? code == "" && sent.SequenceEqual(["exit"]) : code == "NativeSessionNotRunning", $"Exit {started} {completed} {lifecycle}: {code}");
            }
            Require(Code(() => new QuietRuntime().MarkIgnored()) == "RecallCursorUnavailable", "An event was ignored without a recall cursor");
            return Task.CompletedTask;
        });

        await run("runtime records a failed recall write, a truncated text stream and a second completion as errors", async () =>
        {
            string root = Path.Combine(Path.GetTempPath(), "quiet-runtime-" + Guid.NewGuid().ToString("N"));
            try
            {
                var writer = await RecallStore.CreateAsync(root, null, new RecallAnalysisSettings("Bytes", "Bytes", null, 1024));
                await writer.CompleteAsync(true, null);
                var (recording, _) = Scripted([new EngineReply(new { Data = new { Completed = false, Stream = "stdout", Execution = (object?)null } }, [7])]);
                recording.Request = new Hashtable { ["StdOutEncoding"] = "Bytes" };
                recording.RecallWriter = writer;
                Require(recording.ReadEvent() is not null && recording.RecallSaveFailed && Phases(recording) == "RecallWriteFailed/SaveRecall", "A failed recall write was hidden: " + Phases(recording));
                await writer.DisposeAsync();
            }
            finally { if (Directory.Exists(root)) Directory.Delete(root, true); }

            WithRunspace(() =>
            {
                var text = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["MaxRecordBytes"] = 64 } };
                text.StreamBlock("stdout", [0xE2, 0x82]);
                text.CompleteStreams();
                Require(!text.AnalysisComplete && Codes(text) == "DecodeIncomplete", "A truncated character was accepted: " + Codes(text));
                var twice = new QuietRuntime { Request = new Hashtable { ["OnComplete"] = ScriptBlock.Create("param($r) 1") } };
                twice.CompleteAnalysis();
                twice.CompleteAnalysis();
                Require(Equals(twice.Data, 1) && !twice.AnalysisComplete && Phases(twice) == "CompleteCallbackFailed/Complete" && Message(twice) == "CompleteAlreadyInvoked", "A second completion ran: " + Phases(twice));
            });
        });

        await run("runtime callbacks name the failing stream, events keep custom objects, and listeners and cancellation tokens are read plainly", () =>
        {
            WithRunspace(() =>
            {
                var failing = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["OnStdOut"] = ScriptBlock.Create("param($e,$r) throw 'broken'") } };
                failing.StreamBlock("stdout", [1]);
                Require(Message(failing).StartsWith("OnStdOut: broken", StringComparison.Ordinal), "The failing stream was not named: " + Message(failing));
                var emitting = new QuietRuntime { CollectEvents = true };
                var custom = new PSObject();
                custom.Properties.Add(new PSNoteProperty("A", 1));
                emitting.Emit("custom", custom);
                emitting.Emit("number", PSObject.AsPSObject(5));
                Require(ReferenceEquals(PropertyReader.Get(emitting.Events[0], "Data"), custom) && PropertyReader.Get(emitting.Events[1], "Data") is 5, "An event value was not normalized");
                Require(Code(() => QuietRuntime.Callback("text", [], false)) == "CallbackMustBeScriptBlock", "A text callback was run");
                Require(Code(() => QuietRuntime.NormalizeListeners(5)) == "ListenerMustBeScriptBlock" && Code(() => QuietRuntime.NormalizeListeners("text")) == "ListenerMustBeScriptBlock"
                    && Code(() => QuietRuntime.NormalizeListeners(new object[] { 1 })) == "ListenerMustBeScriptBlock", "A listener that is no block was accepted");
                var flagged = new PSObject();
                flagged.Properties.Add(new PSNoteProperty("IsCancellationRequested", true));
                using var source = new CancellationTokenSource();
                Require(QuietRuntime.CancellationRequested(new Hashtable { ["CancellationToken"] = flagged }) && !QuietRuntime.CancellationRequested(new Hashtable { ["CancellationToken"] = source.Token }), "A cancellation token was misread");
                source.Cancel();
                Require(QuietRuntime.CancellationRequested(new Hashtable { ["CancellationToken"] = source.Token }), "A cancelled token was ignored");
            });
            // A capture stores the characters of a named line ending, and a record byte as a number of its own.
            foreach (var (name, characters) in new[] { ("LF", "\n"), ("CRLF", "\r\n"), ("crlf", "\r\n") })
            {
                var settings = RuntimeCmdlet.RecallSettings(new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Bytes", ["RecordDelimiter"] = name, ["MaxRecordBytes"] = 5 });
                Require(settings == new RecallAnalysisSettings("Utf8", "Bytes", characters, 5), "Recall settings: " + settings);
            }
            Require(RuntimeCmdlet.RecallSettings(new Hashtable { ["StdOutEncoding"] = "Bytes", ["StdErrEncoding"] = "Bytes", ["RecordByte"] = PSObject.AsPSObject(200), ["MaxRecordBytes"] = 5 }) == new RecallAnalysisSettings("Bytes", "Bytes", null, 5, 200), "Recall settings lost the record byte");
            Require(Code(() => RuntimeCmdlet.RecallSettings(new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["RecordDelimiter"] = "\n", ["MaxRecordBytes"] = 5 })).StartsWith("InvalidRecordDelimiter", StringComparison.Ordinal), "A delimiter that is no name was stored");
            Require(RuntimeCmdlet.RecallSettings(new Hashtable { ["StdOutEncoding"] = "Utf16", ["StdErrEncoding"] = "Other", ["MaxRecordBytes"] = 1 }) == new RecallAnalysisSettings("Utf16", "Utf8", null, 1), "Default recall settings");
            Require(RuntimeCmdlet.RecallSettings(new Hashtable { ["StdErrEncoding"] = "Bytes", ["MaxRecordBytes"] = 1 }) == new RecallAnalysisSettings("Utf8", "Bytes", null, 1), "Default stdout recall setting");
            return Task.CompletedTask;
        });

        await run("property: event handlers run in order for the same event, stop at the first failure and name the failing block only among several", () =>
        {
            WithRunspace(() =>
            {
                foreach (string name in new[] { "OnOutput", "OnStdOut", "OnStdErr", "OnComplete" })
                    for (int count = 1; count <= 4; count++)
                        for (int failing = 0; failing <= count; failing++)
                        {
                            // The last value of failing is past the end: every block succeeds.
                            string parameters = name == "OnComplete" ? "param($r) " : "param($e,$r) ";
                            object[] blocks = Enumerable.Range(0, count).Select(index => (object)ScriptBlock.Create(parameters + (index == failing ? "throw 'stop'" : "$r.State.Add(" + index + ")"))).ToArray();
                            var runtime = new QuietRuntime { State = new List<object>(), Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["StdErrEncoding"] = "Bytes", [name] = blocks } };
                            string stream = name == "OnStdErr" ? "stderr" : "stdout";
                            if (name == "OnComplete") runtime.CompleteAnalysis(); else { runtime.StreamBlock(stream, [1]); runtime.StreamBlock(stream, [2]); }
                            string ran = string.Join(",", (List<object>)runtime.State!);
                            string once = string.Join(",", Enumerable.Range(0, failing == count ? count : failing));
                            string label = name + " " + count + "/" + failing + ": ";
                            Require(ran == (failing == count && name != "OnComplete" ? once + "," + once : once), label + "ran " + ran);
                            string expected = failing == count ? "" : count > 1 ? name + "[" + failing + "]: stop" : name is "OnStdOut" or "OnStdErr" ? name + ": stop" : "stop";
                            Require(Message(runtime) == expected && runtime.Errors.Count == (failing == count ? 0 : 1) && runtime.AnalysisComplete == (failing == count), label + "error " + Message(runtime));
                            Require(failing == count || Phases(runtime) == (name == "OnComplete" ? "CompleteCallbackFailed/Complete" : "OutputCallbackFailed/Output"), label + "phase " + Phases(runtime));
                        }

                var ordered = new QuietRuntime
                {
                    State = new List<object>(),
                    Request = new Hashtable
                    {
                        ["StdOutEncoding"] = "Bytes",
                        ["OnStdOut"] = new object[] { ScriptBlock.Create("param($e,$r) $r.State.Add('s0:' + $e.ByteCount)"), ScriptBlock.Create("param($e,$r) $r.State.Add('s1:' + $e.ByteCount)") },
                        ["OnOutput"] = new object[] { ScriptBlock.Create("$args[0] = $null"), ScriptBlock.Create("param($e,$r) $r.State.Add('o1:' + $e.ByteCount)") },
                    },
                };
                ordered.StreamBlock("stdout", [1, 2]);
                Require(string.Join(",", (List<object>)ordered.State!) == "o1:2,s0:2,s1:2", "Handlers of one event: " + string.Join(",", (List<object>)ordered.State!) + " " + Message(ordered));
            });
            return Task.CompletedTask;
        });

        await run("property: a stream handler without a delimiter reads lines, whatever the blocks and the line endings", () =>
        {
            WithRunspace(() =>
            {
                byte[] bytes = System.Text.Encoding.UTF8.GetBytes("é1\r\n\n漢\rb\n\r\r\nlast");
                string[] lines = ["é1", "", "漢\rb", "\r", "last"];
                foreach (string handler in new[] { "OnStdOut", "OnStdErr" })
                    for (int cut = 0; cut <= bytes.Length; cut++)
                    {
                        string stream = handler == "OnStdOut" ? "stdout" : "stderr";
                        var runtime = new QuietRuntime { State = new List<object>(), Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["MaxRecordBytes"] = 64, [handler] = ScriptBlock.Create("param($e,$r) $r.State.Add($e.Text)") } };
                        runtime.StreamBlock(stream, bytes[..cut]);
                        runtime.StreamBlock(stream, bytes[cut..]);
                        runtime.CompleteStreams();
                        Require(((List<object>)runtime.State!).Cast<string>().SequenceEqual(lines) && runtime.AnalysisComplete, handler + " cut at " + cut + ": " + string.Join("|", (List<object>)runtime.State!) + " " + Message(runtime));
                    }

                List<object> Read(string text, params (string Key, object? Value)[] options)
                {
                    var request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["MaxRecordBytes"] = 64 };
                    foreach (var (key, value) in options) request[key] = value;
                    var runtime = new QuietRuntime { State = new List<object>(), Request = request };
                    runtime.StreamBlock("stdout", System.Text.Encoding.UTF8.GetBytes(text));
                    runtime.CompleteStreams();
                    Require(runtime.AnalysisComplete, "Read " + text + ": " + Message(runtime));
                    return (List<object>)runtime.State!;
                }

                ScriptBlock add = ScriptBlock.Create("param($e,$r) $r.State.Add($e.Text)"), kind = ScriptBlock.Create("param($e,$r) $r.State.Add($e.Kind + ':' + $e.ByteCount)");
                Require(Read("a\r\nb\r\n", ("OnOutput", add)).SequenceEqual(["a\r\nb\r\n"]), "A general handler alone was framed");
                Require(Read("a\r\nb\r\n", ("OnOutput", add), ("OnStdErr", ScriptBlock.Create(""))).SequenceEqual(["a", "b"]), "The general handler did not share the lines");
                Require(Read("a\nb\r\n", ("OnStdOut", add), ("RecordDelimiter", "CRLF")).SequenceEqual(["a\nb"]), "An explicit delimiter gave way to the default lines");
                Require(Read("a;b\r\n", ("OnStdOut", add), ("RecordByte", 59)).SequenceEqual(["a", "b\r\n"]), "A record byte gave way to the default lines");
                Require(Read("a\n\r", ("OnStdOut", add)).SequenceEqual(["a", "\r"]) && Read("a\n\r", ("OnOutput", add), ("RecordDelimiter", "LF")).SequenceEqual(["a", "\r"]), "Default lines and LF read a lone final carriage return differently");
                Require(Read("a\nb\n", ("OnStdOut", kind), ("StdOutEncoding", "Bytes")).SequenceEqual(["Bytes:4"]), "A byte stream was framed");
            });
            return Task.CompletedTask;
        });

        await run("each stream is decoded with its own encoding, and the terminal follows stdout", () =>
        {
            WithRunspace(() =>
            {
                // "é" and a line feed in UTF-16, cut inside the first character.
                byte[][] blocks = [[0xE9], [0, 0x0A, 0]];
                List<object> Read(string stream, string stdout, string stderr)
                {
                    var runtime = new QuietRuntime { State = new List<object>(), Request = new Hashtable { ["StdOutEncoding"] = stdout, ["StdErrEncoding"] = stderr, ["MaxRecordBytes"] = 2, ["RecordDelimiter"] = "LF", ["OnOutput"] = ScriptBlock.Create("param($e,$r) $r.State.Add($e.Kind + ':' + $e.Text + ':' + $e.ByteCount)") } };
                    foreach (byte[] block in blocks) runtime.StreamBlock(stream, block);
                    runtime.CompleteStreams();
                    if (!runtime.AnalysisComplete) ((List<object>)runtime.State!).Add(Codes(runtime));
                    return (List<object>)runtime.State!;
                }
                foreach (var (stream, stdout, stderr, expected) in new[]
                {
                    ("stdout", "Utf16", "Utf8", "Text:é:"), ("terminal", "Utf16", "Bytes", "Text:é:"), ("stderr", "Bytes", "Utf16", "Text:é:"), ("stderr", "Utf16", "Bytes", "Bytes::1,Bytes::3"),
                    ("stdout", "Bytes", "Utf16", "Bytes::1,Bytes::3"), ("stdout", "Utf8", "Utf16", "DecodeOrFramingFailed"),
                })
                {
                    string actual = string.Join(",", Read(stream, stdout, stderr));
                    Require(actual == expected, stream + " with " + stdout + "/" + stderr + ": " + actual);
                }
            });
            return Task.CompletedTask;
        });

        await run("completion handlers form a pipeline: a returned value replaces Data, no value keeps it, and a failure keeps the last one", () =>
        {
            WithRunspace(() =>
            {
                var chained = new QuietRuntime { Data = 1, State = new List<object>(), Request = new Hashtable { ["OnComplete"] = new object[] { ScriptBlock.Create("param($r) $r.Data + 1"), ScriptBlock.Create("param($r) $r.State.Add($r.Data)"), ScriptBlock.Create("param($r) $r.Data * 10") } } };
                chained.CompleteAnalysis();
                Require(Equals(chained.Data, 20) && Equals(((List<object>)chained.State!).Single(), 2) && chained.AnalysisComplete, "Chained data: " + chained.Data);
                var broken = new QuietRuntime { Data = 1, Request = new Hashtable { ["OnComplete"] = new object[] { ScriptBlock.Create("param($r) 5"), ScriptBlock.Create("param($r) 6; 7"), ScriptBlock.Create("param($r) 9") } } };
                broken.CompleteAnalysis();
                Require(Equals(broken.Data, 5) && Message(broken) == "OnComplete[1]: CallbackUnexpectedOutput", "A failed completion: " + broken.Data + " " + Message(broken));
            });
            return Task.CompletedTask;
        });

        await run("event handlers are read once until the option is replaced, from one block or a sequence of blocks, and nothing else", () =>
        {
            WithRunspace(() =>
            {
                ScriptBlock first = ScriptBlock.Create("param($e,$r) $r.State.Add('first')"), second = ScriptBlock.Create("param($e,$r) $r.State.Add('second')");
                var list = new List<ScriptBlock> { first };
                var runtime = new QuietRuntime { State = new List<object>(), Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["OnOutput"] = list } };
                runtime.StreamBlock("stdout", [1]);
                list.Add(second);
                runtime.StreamBlock("stdout", [1]);
                Require(string.Join(",", (List<object>)runtime.State!) == "first,first", "A handler added to the list during the call ran");
                runtime.Request["OnOutput"] = second;
                runtime.StreamBlock("stdout", [1]);
                Require(string.Join(",", (List<object>)runtime.State!) == "first,first,second", "A handler replaced during the call did not run");
                Require(QuietRuntime.NormalizeHandlers(first).Single() == first && QuietRuntime.NormalizeHandlers(PSObject.AsPSObject(new object[] { PSObject.AsPSObject(first), second })).SequenceEqual([first, second]), "Handler blocks changed");
                Require(QuietRuntime.NormalizeListeners(Array.Empty<object>()).Length == 0, "An empty listener list was refused");
                foreach (object? wrong in new object?[] { null, "text", 5, Array.Empty<object>(), new object?[] { first, null }, new object[] { first, "text" }, new Hashtable { ["a"] = first } })
                    Require(Code(() => QuietRuntime.NormalizeHandlers(wrong)) == "CallbackMustBeScriptBlock", "Accepted as handlers: " + wrong);
                var missing = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["OnStdOut"] = null } };
                missing.StreamBlock("stdout", [1]);
                Require(Message(missing) == "OnStdOut: CallbackMustBeScriptBlock", "A missing block: " + Message(missing));
            });
            return Task.CompletedTask;
        });

        await run("a runtime starts empty, names a refused transition, guards its input and sends each control under its own name", () =>
        {
            var fresh = new QuietRuntime();
            Require(fresh.InvocationId == "" && fresh.RootId == "" && fresh.Mode == "Script", "Runtime defaults: " + fresh.InvocationId + "|" + fresh.RootId + "|" + fresh.Mode);
            Require(Code(() => fresh.Transition("Finalized")) == "InvalidLifecycleTransition: Created -> Finalized", "Refused transition: " + Code(() => fresh.Transition("Finalized")));
            var (closed, closedSent) = Scripted([]);
            closed.InputClosed = true;
            Require(Code(() => closed.WriteBytes([1])) == "InputAlreadyClosed" && closedSent.Count == 0, "A closed input was written");
            var (controlled, sent) = Scripted([Reply(new { }), Reply(new { })]);
            controlled.NativeStarted = true;
            controlled.CompleteInput();
            controlled.Cancel();
            Require(controlled.InputClosed && string.Join(",", sent) == "eof,cancel", "Controls: " + string.Join(",", sent));
            Require(QuietRuntime.HasAnalysisCallback(new Hashtable { ["OnStdErr"] = null }) && !QuietRuntime.HasAnalysisCallback(new Hashtable { ["Data"] = null }), "An error-stream callback was not an analysis");
            return Task.CompletedTask;
        });

        await run("runtime text streams report their phase, stop at the first failure and dispose the decoders they skip; callbacks add their time", () =>
        {
            WithRunspace(() =>
            {
                var broken = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["MaxRecordBytes"] = 64 } };
                Require(broken.StreamBlock("stdout", [0xFF]) is null && Phases(broken) == "DecodeOrFramingFailed/Output", "An invalid block: " + Phases(broken));
                var terminal = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["MaxRecordBytes"] = 64 } };
                terminal.StreamBlock("terminal", [0xE2, 0x82]);
                terminal.CompleteStreams();
                Require(Phases(terminal) == "DecodeIncomplete/Drain", "A truncated terminal: " + Phases(terminal));
                var both = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["MaxRecordBytes"] = 64 } };
                both.StreamBlock("stdout", [0xE2, 0x82]);
                both.StreamBlock("stderr", [0xE2, 0x82]);
                both.CompleteStreams();
                Require(Phases(both) == "DecodeIncomplete/Drain", "Draining went on after a failure: " + Phases(both));
                try { both.TextStreams["stderr"].Decode([0x41]); throw new Exception("A skipped decoder was not disposed"); }
                catch (ObjectDisposedException) { }

                // Byte streams are cut on the record byte alone; a line ending never frames them.
                var framed = new QuietRuntime { Data = new List<string>(), Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["StdErrEncoding"] = "Bytes", ["MaxRecordBytes"] = 3, ["RecordByte"] = 0, ["OnOutput"] = ScriptBlock.Create("param($e,$r) $r.Data.Add($e.Stream + ':' + $e.Kind + ':' + ($e.Bytes -join ',') + ':' + $e.ByteCount + ':' + $e.Text)") } };
                var block = (PSObject)framed.StreamBlock("stdout", [1, 0, 0, 2])!;
                Require(((byte[])block.Properties["Bytes"].Value).Length == 4 && block.Properties["Kind"].Value is "Bytes", "A framed byte block did not return the block itself");
                framed.StreamBlock("stderr", [9]);
                framed.StreamBlock("stdout", [3, 0, 4]);
                Require(string.Join("|", (List<string>)framed.Data) == "stdout:Bytes:1:1:|stdout:Bytes::0:|stdout:Bytes:2,3:2:", "Byte records before the end: " + string.Join("|", (List<string>)framed.Data));
                framed.CompleteStreams();
                Require(string.Join("|", ((List<string>)framed.Data).Skip(3)) == "stdout:Bytes:4:1:|stderr:Bytes:9:1:" && framed.AnalysisComplete, "The rest of each byte stream: " + string.Join("|", (List<string>)framed.Data));
                try { _ = framed.ByteStreams["stdout"].Push([1]).ToArray(); throw new Exception("A byte framer was not disposed"); }
                catch (ObjectDisposedException) { }
                var oversized = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["MaxRecordBytes"] = 3, ["RecordByte"] = 0, ["OnOutput"] = ScriptBlock.Create("param($e,$r)") } };
                Require(oversized.StreamBlock("stdout", [1, 2, 3, 0]) is not null && oversized.StreamBlock("stdout", [1, 2, 3, 4]) is null, "A byte record of the limit was refused, or a longer one accepted");
                Require(!oversized.AnalysisComplete && Phases(oversized) == "DecodeOrFramingFailed/Output" && Message(oversized) == "GitRecordTooLarge", "A byte record over the limit: " + Phases(oversized));
                var lines = new QuietRuntime { Data = new List<string>(), Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["MaxRecordBytes"] = 8, ["RecordDelimiter"] = "LF", ["OnOutput"] = ScriptBlock.Create("param($e,$r) $r.Data.Add($e.Bytes -join ',')") } };
                lines.StreamBlock("stdout", [1, 10, 2]);
                lines.CompleteStreams();
                Require(string.Join("|", (List<string>)lines.Data) == "1,10,2" && lines.ByteStreams.Count == 0, "A line ending framed a byte stream");
                var unnamed = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["MaxRecordBytes"] = 8, ["RecordDelimiter"] = "\n", ["OnOutput"] = ScriptBlock.Create("param($e,$r)") } };
                Require(unnamed.StreamBlock("stdout", [65]) is null && Phases(unnamed) == "DecodeOrFramingFailed/Output" && Message(unnamed).StartsWith("InvalidRecordDelimiter", StringComparison.Ordinal), "A delimiter that is no name framed text: " + Phases(unnamed));
                var silent = new QuietRuntime { AnalysisComplete = false, Request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["MaxRecordBytes"] = 8 } };
                Require(silent.StreamBlock("stdout", [0xFF]) is PSObject skipped && skipped.Properties["Text"].Value is null && silent.Errors.Count == 0 && silent.TextStreams.Count == 0, "A failed analysis still decoded a block");

                var output = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Bytes", ["OnOutput"] = ScriptBlock.Create("param($e,$r) throw 'plain'") } };
                output.StreamBlock("stdout", [1]);
                Require(Message(output) == "plain", "The general callback was prefixed: " + Message(output));
                var slow = new QuietRuntime { Request = new Hashtable { ["OnComplete"] = ScriptBlock.Create("param($r) [Threading.Thread]::Sleep(30)") } };
                slow.CompleteAnalysis();
                Require(slow.CallbackMs >= 20, "The completion time was not added: " + slow.CallbackMs);
                var listened = new QuietRuntime { Listeners = [ScriptBlock.Create("param($e,$r) [Threading.Thread]::Sleep(30)"), ScriptBlock.Create("param($e,$r) 1")] };
                listened.Emit("tick", null);
                Require(listened.CallbackMs >= 20, "The listener time was not added: " + listened.CallbackMs);
                Require(Phases(listened) == "ListenerFailed/Emit" && Message(listened) == "Listener[1]: CallbackUnexpectedOutput", "A listener with output: " + Message(listened));
                new QuietRuntime().Emit("alone", null);
            });
            return Task.CompletedTask;
        });

        await run("a scripted native run acknowledges its start, closes written input, cancels a failed interaction or a watch once and ends completing", () =>
        {
            Hashtable Request(params (string Key, object Value)[] extra)
            {
                var request = new Hashtable
                {
                    ["StdOutEncoding"] = "Bytes", ["WorkingDirectory"] = Directory.GetCurrentDirectory(), ["TerminalSize"] = new object[] { 80, 24 }, ["FilePath"] = "tool",
                    ["ArgumentList"] = Array.Empty<string>(), ["Environment"] = new Hashtable(), ["Transport"] = "Pipe", ["TimeoutSeconds"] = 5.0, ["SuccessExitCodes"] = new object[] { 0 },
                    ["ReadBlockBytes"] = 4096, ["DrainTimeoutSeconds"] = 1.0, ["Role"] = "Business",
                };
                foreach (var (key, value) in extra) request[key] = value;
                return request;
            }
            EngineReply Done() => Reply(new { Completed = true, Execution = new { SourceComplete = true } });
            EngineReply Idle() => Reply(new { Completed = false, Execution = (object?)null });

            var (plain, plainSent) = Scripted([Reply(new { }), Reply(new { Accepted = true }), Reply(new { }), Done()]);
            plain.Request = Request(("InputBytes", new byte[] { 7 }));
            plain.Lifecycle = "Running";
            plain.RunNative();
            Require(string.Join(",", plainSent) == "start,input,eof,next" && plain.InputClosed && plain.StartState == "StartAcknowledged" && plain.Lifecycle == "Completing",
                "Plain run: " + string.Join(",", plainSent) + " " + plain.StartState + " " + plain.Lifecycle);

            var (interacting, interactingSent) = Scripted([Reply(new { }), Reply(new { }), Done()]);
            interacting.Request = Request(("Interaction", "not a block"));
            interacting.Lifecycle = "Running";
            interacting.RunNative();
            Require(!interacting.AnalysisComplete && Phases(interacting) == "InteractionFailed/Interaction" && string.Join(",", interactingSent) == "start,cancel,next",
                "Failed interaction: " + Phases(interacting) + " " + string.Join(",", interactingSent));

            var queue = new Queue<EngineReply>([Reply(new { }), Reply(new { }), Idle(), Idle(), Done()]);
            var watchedSent = new List<string>();
            var watched = new QuietRuntime
            {
                InvocationId = "w", Request = Request(), Lifecycle = "Running", WatchCancellation = () => true,
                Exchange = (header, _) => { watchedSent.Add((string)header["Action"]!); return queue.Dequeue(); },
            };
            watched.RunNative();
            Require(string.Join(",", watchedSent) == "start,cancel,next,next,next", "A watch cancellation: " + string.Join(",", watchedSent));
            return Task.CompletedTask;
        });

        await run("storage messages unwrap a PowerShell failure, pipe counters need both streams and local replies keep the protocol bounds", () =>
        {
            Require(InvokeQuietCallCommand.StorageMessage(new RuntimeException("outer", new IOException("inner"))) == "inner"
                && InvokeQuietCallCommand.StorageMessage(new RuntimeException("alone")) == "alone"
                && InvokeQuietCallCommand.StorageMessage(new IOException("plain")) == "plain", "A storage message was not the cause");
            Require(MeasurementTelemetry.SourceBytes(new SourceMeasurement("i", "Root", StdoutBytesRead: null, StderrBytesRead: 2)) is null
                && MeasurementTelemetry.SourceBytes(new SourceMeasurement("i", "Root", StdoutBytesRead: 3, StderrBytesRead: 2)) == 5
                && MeasurementTelemetry.SourceBytes(new SourceMeasurement("i", "Root", TerminalBytesRead: 7)) == 7, "Source bytes");
            Require(Code(() => InProcessEngine.Reply(new { Text = new string('h', Protocol.HeaderLimit) }, null)) == "ResponseTooLarge"
                && Code(() => InProcessEngine.Reply(new { }, new byte[Protocol.BlockSize + 1])) == "ResponseTooLarge"
                && InProcessEngine.Reply(new { }, null).Payload.Length == 0, "A local reply escaped the protocol bounds");
            return Task.CompletedTask;
        });
    }

    /// <summary>A runtime whose engine answers from a queue and records each action sent.</summary>
    private static (QuietRuntime Runtime, List<string> Sent) Scripted(EngineReply[] replies)
    {
        var queue = new Queue<EngineReply>(replies);
        var sent = new List<string>();
        var runtime = new QuietRuntime
        {
            InvocationId = "i", Request = new Hashtable { ["StdOutEncoding"] = "Bytes" },
            Exchange = (header, _) => { sent.Add((string)header["Action"]!); return queue.Dequeue(); },
        };
        return (runtime, sent);
    }

    /// <summary>A reply carrying one Data value and no payload.</summary>
    private static EngineReply Reply(object data) => new(new { Data = data }, []);

    /// <summary>The message of an invalid-operation failure, or an empty text when the action succeeds.</summary>
    private static string Code(Action action)
    {
        try { action(); return ""; }
        catch (Exception error) when (error is InvalidOperationException or InvalidDataException) { return error.Message; }
    }

    /// <summary>Comma-joined code/phase pairs of the runtime errors.</summary>
    private static string Phases(QuietRuntime runtime) => string.Join(",", runtime.Errors.Select(error => ((Hashtable)error)["Code"] + "/" + ((Hashtable)error)["Phase"]));

    /// <summary>Comma-joined error codes of a runtime.</summary>
    private static string Codes(QuietRuntime runtime) => string.Join(",", runtime.Errors.Select(error => ((Hashtable)error)["Code"]));

    /// <summary>The message of the first runtime error.</summary>
    private static string Message(QuietRuntime runtime) => runtime.Errors.Count == 0 ? "" : (string)((Hashtable)runtime.Errors[0])["Message"]!;

    /// <summary>Runs an action with a full-language default runspace for script block callbacks.</summary>
    private static void WithRunspace(Action action)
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
