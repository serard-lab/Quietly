using System.Collections;
using System.Text;
using System.Text.Json;
using Quietly;

/// <summary>The in-process engine over its JSON and typed entry points, with short-lived children of this assembly.</summary>
internal static class InProcessEngineCases
{
    /// <summary>Bound of every engine call, so a lost child fails the case instead of hanging it.</summary>
    private static readonly TimeSpan Bound = TimeSpan.FromSeconds(30);

    /// <summary>Registers the cases; each one owns its engine and database.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="moduleRoot">Core module root holding the native resources.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, string moduleRoot)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quiet-inprocess-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            await run("the engine runs a child through JSON requests: input, end of input, blocks, exit code, release", async () =>
            {
                await using var engine = await InProcessEngine.CreateAsync(Path.Combine(directory, "json.sqlite"), moduleRoot);
                var hello = Data(await Send(engine, new { Action = "hello" }));
                Require(hello.GetProperty("ProtocolVersion").GetInt32() == 1 && !hello.GetProperty("Capture").GetBoolean() && hello.GetProperty("SourceSHA256").GetString()!.Length > 0, "Hello: " + hello);
                Require(Data(await Send(engine, Start("e1", "echo", true, 7))).GetProperty("ProcessId").GetInt32() > 0, "No process identity");
                var accepted = Data(await Send(engine, new { Action = "input", InvocationId = "e1" }, "hello"u8.ToArray()));
                Require(accepted.GetProperty("Accepted").GetBoolean() && !accepted.GetProperty("Closed").GetBoolean(), "Input refused: " + accepted);
                Ok(await Send(engine, new { Action = "eof", InvocationId = "e1" }));
                var (stdout, stderr, execution) = await DrainAsync(id => Send(engine, new { Action = "next", InvocationId = id }), "e1");
                Require(stdout.Contains("\"Input\":\"hello\"", StringComparison.Ordinal) && stderr == "err", "Streams: " + stdout + " / " + stderr);
                Require(Fields(execution, "Outcome", "ExitCode", "StdinBytesWritten", "StderrBytesRead") == "\"Success\",7,5,3", "Execution: " + execution);
                Require(execution.GetProperty("StdoutBytesRead").GetInt64() == Encoding.UTF8.GetByteCount(stdout), "Stdout count: " + execution);
                var closed = Data(await Send(engine, new { Action = "input", InvocationId = "e1" }, "late"u8.ToArray()));
                Require(!closed.GetProperty("Accepted").GetBoolean() && closed.GetProperty("Closed").GetBoolean(), "Input after its end: " + closed);
                Fails(await Send(engine, new { Action = "resize", InvocationId = "e1", Columns = 100, Rows = 30 }), "TerminalResizeUnavailable");
                Ok(await Send(engine, new { Action = "release", InvocationId = "e1" }));
                Fails(await Send(engine, new { Action = "next", InvocationId = "e1" }), null, "KeyNotFoundException");
                Fails(await Send(engine, new { Action = "drop" }), "UnknownAction");
            });

            await run("the engine ends a child on request with the requested status, or cancels it, and refuses a duplicate start", async () =>
            {
                await using var engine = await InProcessEngine.CreateAsync(Path.Combine(directory, "stop.sqlite"), moduleRoot);
                Ok(await Send(engine, Start("e2", "hang", false, 0)));
                Fails(await Send(engine, Start("e2", "hang", false, 0)), "DuplicateInvocation");
                Ok(await Send(engine, new { Action = "exit", InvocationId = "e2", ExitCode = 0 }));
                var (_, _, exited) = await DrainAsync(id => Send(engine, new { Action = "next", InvocationId = id }), "e2");
                Require(Fields(exited, "Outcome", "RequestedExitCode") == "\"Success\",0", "Exit: " + exited);
                Ok(await Send(engine, new { Action = "release", InvocationId = "e2" }));
                Ok(await Send(engine, Start("e3", "hang", false, 0)));
                Ok(await Send(engine, new { Action = "cancel", InvocationId = "e3" }));
                var (_, _, cancelled) = await DrainAsync(id => Send(engine, new { Action = "next", InvocationId = id }), "e3");
                Require(Fields(cancelled, "Outcome") == "\"Cancelled\"", "Cancel: " + cancelled);
                Ok(await Send(engine, new { Action = "release", InvocationId = "e3" }));
            });

            await run("the engine feeds an input file, reports an unreadable one, times out a silent child and ignores a second exit request", async () =>
            {
                await using var engine = await InProcessEngine.CreateAsync(Path.Combine(directory, "inputs.sqlite"), moduleRoot);
                string file = Path.Combine(directory, "input.txt");
                await File.WriteAllTextAsync(file, "from file");
                Ok(await Send(engine, With(Start("f1", "echo", false, 7), ("InputPath", file))));
                var (fed, _, feeding) = await DrainAsync(id => Send(engine, new { Action = "next", InvocationId = id }), "f1");
                Require(fed.Contains("\"Input\":\"from file\"", StringComparison.Ordinal) && Fields(feeding, "StdinBytesWritten", "Outcome") == "9,\"Success\"", "File input: " + fed + " " + feeding);
                var refused = Data(await Send(engine, new { Action = "input", InvocationId = "f1" }, "x"u8.ToArray()));
                Require(!refused.GetProperty("Accepted").GetBoolean() && refused.GetProperty("Closed").GetBoolean(), "A file-fed child took caller input");
                Ok(await Send(engine, new { Action = "release", InvocationId = "f1" }));
                Ok(await Send(engine, With(Start("f2", "echo", false, 7), ("InputPath", Path.Combine(directory, "missing.txt")))));
                var (_, _, unreadable) = await DrainAsync(id => Send(engine, new { Action = "next", InvocationId = id }), "f2");
                Require(Fields(unreadable, "Outcome", "Error") == "\"Failed\",\"InputReadFailed\"", "Missing input file: " + unreadable);
                Ok(await Send(engine, new { Action = "release", InvocationId = "f2" }));
                // The deadline kills the hanging child, so the drain ends long before the child would exit by itself.
                var timing = System.Diagnostics.Stopwatch.StartNew();
                Ok(await Send(engine, With(Start("f3", "hang", false, 0), ("TimeoutSeconds", 0.5))));
                var (_, _, timedOut) = await DrainAsync(id => Send(engine, new { Action = "next", InvocationId = id }), "f3");
                Require(Fields(timedOut, "Outcome") == "\"Timeout\"" && timing.Elapsed < TimeSpan.FromSeconds(20), "Timeout: " + timedOut + " after " + timing.Elapsed);
                Ok(await Send(engine, new { Action = "exit", InvocationId = "f3", ExitCode = 0 }));
                Require(Fields(Data(await Send(engine, new { Action = "next", InvocationId = "f3" })).GetProperty("Execution"), "Outcome", "RequestedExitCode") == "\"Timeout\",null", "An exit request rewrote a timeout");
                Ok(await Send(engine, new { Action = "release", InvocationId = "f3" }));
                Ok(await Send(engine, Start("f4", "hang", false, 0)));
                Ok(await Send(engine, new { Action = "exit", InvocationId = "f4", ExitCode = 0 }));
                Ok(await Send(engine, new { Action = "exit", InvocationId = "f4", ExitCode = 9 }));
                var (_, _, first) = await DrainAsync(id => Send(engine, new { Action = "next", InvocationId = id }), "f4");
                Require(Fields(first, "RequestedExitCode", "Outcome") == "0,\"Success\"", "A second exit request won: " + first);
                Ok(await Send(engine, new { Action = "release", InvocationId = "f4" }));
            });

            // Windows serves the terminal through ConPTY, Unix through the verified quietly-pty bridge of the module.
            await run("the engine runs a terminal child, resizes it, cancels it and counts terminal bytes only", async () =>
            {
                await using var engine = await InProcessEngine.CreateAsync(Path.Combine(directory, "terminal.sqlite"), moduleRoot);
                // A child that stays alive, so the terminal still exists when it is resized.
                Ok(await Send(engine, With(Start("p1", "hang", false, 0), ("Transport", "Pty"))));
                // A read may end before the first byte crosses the Unix bridge: wait, within a bound, for the first block.
                JsonElement first = default;
                for (int read = 0; read < 300; read++)
                {
                    first = Data(await Send(engine, new { Action = "next", InvocationId = "p1" }));
                    if (first.GetProperty("Stream").ValueKind != JsonValueKind.Null || first.GetProperty("Completed").GetBoolean()) break;
                }
                Require(first.GetProperty("Stream").GetString() == "terminal", "The first block is not terminal output: " + first);
                Ok(await Send(engine, new { Action = "resize", InvocationId = "p1", Columns = 999, Rows = 30 }));
                Fails(await Send(engine, new { Action = "resize", InvocationId = "p1", Columns = 0, Rows = 30 }), null, "ArgumentOutOfRangeException");
                Ok(await Send(engine, new { Action = "cancel", InvocationId = "p1" }));
                var (_, stderr, execution) = await DrainAsync(id => Send(engine, new { Action = "next", InvocationId = id }), "p1", "terminal");
                Require(stderr.Length == 0, "A terminal child had a separate error stream");
                Require(Fields(execution, "Outcome", "StdoutBytesRead", "StderrBytesRead") == "\"Cancelled\",null,null" && execution.GetProperty("TerminalBytesRead").GetInt64() > 0, "Terminal counters: " + execution);
                Ok(await Send(engine, new { Action = "release", InvocationId = "p1" }));
            });

            await run("the engine stores, queries, aggregates and scrubs metadata through JSON requests and refuses a bad frame", async () =>
            {
                await using var engine = await InProcessEngine.CreateAsync(Path.Combine(directory, "metadata.sqlite"), moduleRoot);
                Require(Data(await Send(engine, new { Action = "save", Kind = "invocation", MeasurePhases = true, Metadata = new { InvocationId = "m1", Context = "c" } })).ValueKind == JsonValueKind.Object, "No save timings");
                Ok(await Send(engine, new { Action = "save", Kind = "invocation", Metadata = new { InvocationId = "m2", Context = "c" } }));
                Require(Data(await Send(engine, new { Action = "query", From = 0L, To = long.MaxValue, Context = "c" })).GetProperty("Rows").GetArrayLength() == 2, "Query lost a row");
                var gain = Data(await Send(engine, new { Action = "gain", From = 0L, To = long.MaxValue }));
                for (int attempt = 0; gain.TryGetProperty("Pending", out _) && attempt < 500; attempt++)
                    gain = Data(await Send(engine, new { Action = "gain-poll", ReportId = gain.GetProperty("ReportId").GetString() }));
                Require(gain.TryGetProperty("Report", out var summary) && summary.GetProperty("Invocations").GetInt32() == 2 && gain.GetProperty("GroupsComplete").GetBoolean(), "Gain: " + gain);
                Fails(await Send(engine, new { Action = "gain-next", ReportId = "missing", After = 0 }), null, "KeyNotFoundException");
                Ok(await Send(engine, new { Action = "gain-release", ReportId = "missing" }));
                Require(Data(await Send(engine, new { Action = "allocations", Precise = false })).ValueKind == JsonValueKind.Object, "No allocation snapshot");
                Fails(await Send(engine, new { Action = "scrub" }), "ExplicitPrivacyScrubConfirmationRequired");
                Require(Data(await Send(engine, new { Action = "scrub", Confirmed = true })).GetProperty("ChangedEvents").GetInt32() == 0, "A scrub changed safe rows");
                Ok(await Send(engine, new { Action = "shutdown" }));
                await Throws("ProtocolMismatch", () => engine.RequestAsync(JsonSerializer.SerializeToUtf8Bytes(new { Version = 2, RequestId = "r", Action = "hello" }), []));
                await Throws("InvalidFrameLength", () => engine.RequestAsync("{"u8.ToArray(), []));
                await Throws("InvalidFrameLength", () => engine.RequestAsync(JsonSerializer.SerializeToUtf8Bytes(new { Version = 1, RequestId = "r", Action = "hello" }), new byte[16385]));
            });

            await run("the engine pages a gain of 130 contexts through typed requests, caps open reports at eight and serves typed maintenance", async () =>
            {
                await using var engine = await InProcessEngine.CreateAsync(Path.Combine(directory, "paged.sqlite"), moduleRoot);
                Func<object, IDictionary> adapt = MetadataAdapter.Instance;
                IDictionary Typed(string action, params (string Name, object? Value)[] fields)
                {
                    var header = new Hashtable { ["Version"] = 1, ["RequestId"] = action, ["Action"] = action };
                    foreach (var (name, value) in fields) header[name] = value;
                    return header;
                }
                for (int index = 0; index < 130; index++)
                    Ok(await engine.MetadataAsync(Typed("save", ("Kind", "invocation"), ("Metadata", new Hashtable { ["InvocationId"] = "g" + index, ["Context"] = "context-" + index })), adapt));
                var first = Data(await engine.MetadataAsync(Typed("gain", ("From", 0L), ("To", long.MaxValue)), adapt));
                for (int attempt = 0; first.TryGetProperty("Pending", out _) && attempt < 500; attempt++)
                    first = Data(await engine.MetadataAsync(Typed("gain-poll", ("ReportId", first.GetProperty("ReportId").GetString())), adapt));
                Require(Fields(first, "GroupsComplete", "After") == "false,128" && first.GetProperty("Groups").GetArrayLength() == 128, "First page: " + Fields(first, "GroupsComplete", "After"));
                string id = first.GetProperty("ReportId").GetString()!;
                var polled = Data(await Send(engine, new { Action = "gain-poll", ReportId = id }));
                Require(Fields(polled, "After") == "128", "A JSON poll did not restart at the first page");
                Fails(await engine.MetadataAsync(Typed("gain-next", ("ReportId", id), ("After", 999)), adapt), "InvalidGainGroupCursor");
                var reopened = Data(await engine.MetadataAsync(Typed("gain", ("From", 0L), ("To", long.MaxValue)), adapt));
                for (int attempt = 0; reopened.TryGetProperty("Pending", out _) && attempt < 500; attempt++)
                    reopened = Data(await engine.MetadataAsync(Typed("gain-poll", ("ReportId", reopened.GetProperty("ReportId").GetString())), adapt));
                var last = Data(await engine.MetadataAsync(Typed("gain-next", ("ReportId", reopened.GetProperty("ReportId").GetString()), ("After", 128)), adapt));
                Require(Fields(last, "GroupsComplete", "ReportId", "After") == "true,null,null" && last.GetProperty("Groups").GetArrayLength() == 2, "Last page: " + last);
                // The JSON requests page and release a report the same way.
                async Task<string> OpenJsonAsync()
                {
                    var page = Data(await Send(engine, new { Action = "gain", From = 0L, To = long.MaxValue }));
                    for (int attempt = 0; page.TryGetProperty("Pending", out _) && attempt < 500; attempt++)
                        page = Data(await Send(engine, new { Action = "gain-poll", ReportId = page.GetProperty("ReportId").GetString() }));
                    return page.GetProperty("ReportId").GetString()!;
                }
                var jsonLast = Data(await Send(engine, new { Action = "gain-next", ReportId = await OpenJsonAsync(), After = 128 }));
                Require(Fields(jsonLast, "GroupsComplete", "After") == "true,null" && jsonLast.GetProperty("Groups").GetArrayLength() == 2, "JSON last page: " + jsonLast);
                string dropped = await OpenJsonAsync();
                Ok(await Send(engine, new { Action = "gain-release", ReportId = dropped }));
                Fails(await Send(engine, new { Action = "gain-poll", ReportId = dropped }), null, "KeyNotFoundException");
                var open = new List<string>();
                for (int index = 0; index < 8; index++)
                {
                    var page = Data(await engine.MetadataAsync(Typed("gain", ("From", 0L), ("To", long.MaxValue)), adapt));
                    for (int attempt = 0; page.TryGetProperty("Pending", out _) && attempt < 500; attempt++)
                        page = Data(await engine.MetadataAsync(Typed("gain-poll", ("ReportId", page.GetProperty("ReportId").GetString())), adapt));
                    open.Add(page.GetProperty("ReportId").GetString()!);
                }
                Fails(await engine.MetadataAsync(Typed("gain", ("From", 0L), ("To", long.MaxValue)), adapt), "GainReportCapacityExceeded");
                // A refused page releases its report, which frees one of the eight places.
                Fails(await engine.MetadataAsync(Typed("gain-next", ("ReportId", open[0]), ("After", -1)), adapt), "InvalidGainGroupCursor");
                var freed = Data(await engine.MetadataAsync(Typed("gain", ("From", 0L), ("To", long.MaxValue)), adapt));
                for (int attempt = 0; freed.TryGetProperty("Pending", out _) && attempt < 500; attempt++)
                    freed = Data(await engine.MetadataAsync(Typed("gain-poll", ("ReportId", freed.GetProperty("ReportId").GetString())), adapt));
                open[0] = freed.GetProperty("ReportId").GetString()!;
                foreach (string report in open) Ok(await engine.MetadataAsync(Typed("gain-release", ("ReportId", report)), adapt));
                Ok(await engine.MetadataAsync(Typed("gain-release", ("ReportId", id)), adapt));
                Require(Data(await engine.MetadataAsync(Typed("allocations", ("Precise", true)), adapt)).ValueKind == JsonValueKind.Object, "No typed allocation snapshot");
                Fails(await engine.MetadataAsync(Typed("scrub", ("Confirmed", false)), adapt), "ExplicitPrivacyScrubConfirmationRequired");
                Require(Data(await engine.MetadataAsync(Typed("scrub", ("Confirmed", true)), adapt)).GetProperty("ChangedEvents").GetInt32() == 0, "A scrub changed safe rows");
                // An unfinished report stays open until the engine is disposed, which releases it.
                var unfinished = Data(await engine.MetadataAsync(Typed("gain", ("From", 0L), ("To", long.MaxValue)), adapt));
                Require(unfinished.TryGetProperty("ReportId", out _), "No report was left open");
                Ok(await engine.MetadataAsync(Typed("shutdown"), adapt));
            });

            await run("the engine runs a child through typed calls and refuses oversized identities, blocks and calls after disposal", async () =>
            {
                var engine = await InProcessEngine.CreateAsync(Path.Combine(directory, "typed.sqlite"), moduleRoot);
                Func<object, IDictionary> adapt = _ => throw new Exception("Unexpected adaptation");
                var start = new Hashtable
                {
                    ["Version"] = 1, ["RequestId"] = "s", ["Action"] = "start", ["InvocationId"] = "t1", ["FilePath"] = EngineCaseHost.FileName,
                    ["ArgumentList"] = Arguments("echo"), ["WorkingDirectory"] = Path.GetTempPath(), ["Environment"] = new Hashtable(), ["Transport"] = "Pipe",
                    ["Columns"] = 80, ["Rows"] = 24, ["TimeoutSeconds"] = 30.0, ["SuccessExitCodes"] = new object[] { 7 }, ["KeepInputOpen"] = true,
                };
                Require(Header(await engine.MetadataAsync(start, adapt)).GetProperty("Ok").GetBoolean(), "Typed start failed");
                Ok(await engine.ControlAsync(LocalControl.Input, "t1", "c1", "typed"u8.ToArray()).WaitAsync(Bound));
                Ok(await engine.ControlAsync(LocalControl.Eof, "t1", "c2", []).WaitAsync(Bound));
                var (stdout, _, execution) = await DrainAsync(id => engine.ReadAsync(id, "r"), "t1");
                Require(stdout.Contains("\"Input\":\"typed\"", StringComparison.Ordinal) && Fields(execution, "ExitCode") == "7", "Typed run: " + stdout);
                Fails(await engine.ControlAsync((LocalControl)99, "t1", "c9", []), null, "ArgumentOutOfRangeException");
                Ok(await engine.ControlAsync(LocalControl.Release, "t1", "c3", []));
                Fails(await engine.ReadAsync("t1", "r"), null, "KeyNotFoundException");
                Fails(await engine.ControlAsync(LocalControl.Resize, "missing", "c4", [], 80, 24), null, "KeyNotFoundException");
                string wide = new('x', 129);
                await Throws("ControlIdentityTooLarge", () => engine.ReadAsync(wide, "r"));
                await Throws("ControlIdentityTooLarge", () => engine.ReadAsync("t1", wide));
                await Throws("ControlIdentityTooLarge", () => engine.ControlAsync(LocalControl.Eof, wide, "c", []));
                await Throws("ControlIdentityTooLarge", () => engine.ControlAsync(LocalControl.Eof, "t1", wide, []));
                await Throws("InputBlockTooLarge", () => engine.ControlAsync(LocalControl.Input, "t1", "c", new byte[16385]));
                Fails(await engine.MetadataAsync(new Hashtable { ["Version"] = 2, ["RequestId"] = "v", ["Action"] = "hello" }, adapt), "ProtocolMismatch");
                Fails(await engine.MetadataAsync(new Hashtable { ["Version"] = 1, ["RequestId"] = wide, ["Action"] = "hello" }, adapt), "ProtocolMismatch");
                var anonymous = Header(await engine.MetadataAsync(new Hashtable { ["Version"] = 2, ["Action"] = "hello" }, adapt));
                Require(anonymous.GetProperty("RequestId").GetString() == "", "A missing request identity was invented");
                Fails(await engine.MetadataAsync(new Hashtable { ["Version"] = 1, ["RequestId"] = "u", ["Action"] = "drop" }, adapt), "UnknownMetadataAction");
                Fails(await engine.MetadataAsync(new Hashtable { ["Version"] = 1, ["RequestId"] = "u", ["Action"] = "drop", ["Extra"] = 1 }, adapt), "MeasurementSchemaRejected");
                Fails(await engine.MetadataAsync(new Hashtable { ["Version"] = 1, ["RequestId"] = "g", ["Action"] = "gain-poll", ["ReportId"] = "missing" }, adapt), null, "KeyNotFoundException");
                // Identities, frames and replies are bounded inclusively.
                string exact = new('x', 128);
                Fails(await engine.ReadAsync(exact, "r"), null, "KeyNotFoundException");
                Fails(await engine.ReadAsync("t1", exact), null, "KeyNotFoundException");
                Fails(await engine.ControlAsync(LocalControl.Eof, exact, "c", []), null, "KeyNotFoundException");
                Fails(await engine.ControlAsync(LocalControl.Eof, "t1", exact, []), null, "KeyNotFoundException");
                Require(Header(await engine.MetadataAsync(new Hashtable { ["Version"] = 1, ["RequestId"] = exact, ["Action"] = "hello" }, adapt)).GetProperty("Ok").GetBoolean(), "A 128-character request identity was refused");
                try { await engine.RequestAsync("{}"u8.ToArray(), []); throw new Exception("A frame without a version was read"); }
                catch (KeyNotFoundException) { }
                string prefix = "{\"Version\":1,\"RequestId\":\"x\",\"Action\":\"hello\",\"Pad\":\"";
                byte[] largest = Encoding.UTF8.GetBytes(prefix + new string('p', ProtocolSpecification.HeaderLimit - prefix.Length - 2) + "\"}");
                Require(largest.Length == ProtocolSpecification.HeaderLimit, "The largest frame was built wrong");
                Ok(await engine.RequestAsync(largest, new byte[ProtocolSpecification.BlockSize]).WaitAsync(Bound));
                var widest = InProcessEngine.Reply(new { P = new string('x', ProtocolSpecification.HeaderLimit - 8) }, new byte[ProtocolSpecification.BlockSize]);
                Require(widest.HeaderJson!.Length == ProtocolSpecification.HeaderLimit && widest.Payload.Length == ProtocolSpecification.BlockSize, "A reply at the limits was refused or cut");
                // Disposal ends a child that is still running.
                start["InvocationId"] = "t2"; start["ArgumentList"] = Arguments("hang");
                var running = Header(await engine.MetadataAsync(start, adapt));
                Require(running.GetProperty("Ok").GetBoolean(), "Second typed start failed");
                using var hanging = System.Diagnostics.Process.GetProcessById(running.GetProperty("Data").GetProperty("ProcessId").GetInt32());
                await engine.DisposeAsync().AsTask().WaitAsync(Bound);
                Require(hanging.WaitForExit(10000), "Disposal left a child running");
                await engine.DisposeAsync();
                await Disposed(() => engine.ReadAsync("t1", "r"));
                await Disposed(() => engine.ControlAsync(LocalControl.Eof, "t1", "c", []));
                await Disposed(() => engine.MetadataAsync(new Hashtable { ["Version"] = 1, ["RequestId"] = "h", ["Action"] = "hello" }, adapt));
                await Disposed(() => engine.RequestAsync(JsonSerializer.SerializeToUtf8Bytes(new { Version = 1, RequestId = "r", Action = "hello" }), []));
            });

            await run("a gain still scanning answers a pending heartbeat, then its page once the storage is free", async () =>
            {
                string database = Path.Combine(directory, "pending.sqlite");
                await using var engine = await InProcessEngine.CreateAsync(database, moduleRoot);
                // The held write gate stalls the queued preparation, and the gain scan waits behind it on the storage worker.
                var lease = await MeasurementWriteGate.EnterAsync(database);
                JsonElement gain;
                try
                {
                    Ok(await Send(engine, With(Start("w1", "echo", false, 0), ("PrepareMeasurements", true))));
                    gain = Data(await Send(engine, new { Action = "gain", From = 0L, To = long.MaxValue }));
                    Require(Fields(gain, "Pending") == "true" && gain.GetProperty("ReportId").GetString()!.Length == 32, "No heartbeat: " + gain);
                }
                finally { lease.Dispose(); }
                for (int attempt = 0; gain.TryGetProperty("Pending", out _) && attempt < 500; attempt++)
                    gain = Data(await Send(engine, new { Action = "gain-poll", ReportId = gain.GetProperty("ReportId").GetString() }));
                Require(Fields(gain, "GroupsComplete") == "true", "The gain never completed: " + gain);
            });

            await run("the engine session refuses input to a full child, ends the children it releases or disposes and cancels released and abandoned scans", async () =>
            {
                string database = Path.Combine(directory, "session.sqlite");
                var session = await EngineSession.CreateAsync(database, moduleRoot);
                string native = Path.Combine(moduleRoot, "resources", "runtime", "runtimes", System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier, "native");
                Require(Quietly.Storage.Database.NativeDirectory == native, "Native directory: " + Quietly.Storage.Database.NativeDirectory);
                async Task<JsonElement> Execute(object request, byte[]? input = null) =>
                    JsonSerializer.SerializeToElement((await session.ExecuteAsync(JsonSerializer.SerializeToElement(request), input ?? []).WaitAsync(Bound)).Data);
                // A child that never reads fills its pipe, then the bounded queue: a write is refused while input stays open.
                using var full = System.Diagnostics.Process.GetProcessById((await Execute(Start("s1", "hang", true, 0))).GetProperty("ProcessId").GetInt32());
                JsonElement refused = default;
                for (int attempt = 0; attempt < 256; attempt++)
                {
                    refused = await Execute(new { Action = "input", InvocationId = "s1" }, new byte[ProtocolSpecification.BlockSize]);
                    if (!refused.GetProperty("Accepted").GetBoolean()) break;
                }
                Require(Fields(refused, "Accepted", "Closed") == "false,false", "A full queue was never refused, or was reported closed: " + refused);
                await Execute(new { Action = "release", InvocationId = "s1" });
                Require(full.WaitForExit(10000), "A released child kept running");

                // The held write gate stalls the queued preparation, and every scan waits behind it on the storage worker.
                var lease = await MeasurementWriteGate.EnterAsync(database);
                Task disposing = Task.CompletedTask;
                System.Diagnostics.Process? last = null;
                try
                {
                    await Execute(With(Start("s2", "echo", false, 0), ("PrepareMeasurements", true)));
                    string released = (await Execute(new { Action = "gain", From = 0L, To = long.MaxValue })).GetProperty("ReportId").GetString()!;
                    var job = session.GainReports[released];
                    await Execute(new { Action = "gain-release", ReportId = released });
                    Require(job.Cancellation.IsCancellationRequested && !session.GainReports.ContainsKey(released), "A released scan was not cancelled");
                    var abandoned = session.GainReports[(await Execute(new { Action = "gain", From = 0L, To = long.MaxValue })).GetProperty("ReportId").GetString()!];
                    last = System.Diagnostics.Process.GetProcessById((await Execute(Start("s3", "hang", false, 0))).GetProperty("ProcessId").GetInt32());
                    disposing = session.DisposeAsync().AsTask();
                    for (int wait = 0; !abandoned.Cancellation.IsCancellationRequested && wait < 1000; wait++) await Task.Delay(10);
                    Require(abandoned.Cancellation.IsCancellationRequested, "Disposal left a scan running");
                }
                finally { lease.Dispose(); }
                await disposing.WaitAsync(Bound);
                using (last) Require(last!.WaitForExit(10000), "Disposal left a child running");
                // Disposal waits for the storage worker, so the preparation queued behind the gate has run.
                Require(File.Exists(database), "Disposal did not wait for the queued preparation");
                // A released store takes no request; one left open answers this scrub with its missing confirmation.
                try { await Execute(new { Action = "scrub" }); throw new Exception("Disposal left the store open"); }
                catch (System.Threading.Channels.ChannelClosedException) { }
            });

            await run("a released scan that fails later keeps its failure from the unobserved-task handler", async () =>
            {
                string foreign = Path.Combine(directory, "foreign.sqlite");
                using (var database = new Quietly.Storage.Database(foreign, true)) database.Execute("PRAGMA user_version=0", []);
                await using var store = new MeasurementStore(foreign);
                AggregateException? unobserved = null;
                void Watch(object? sender, UnobservedTaskExceptionEventArgs failure) { if (failure.Exception.InnerExceptions.Any(error => error.Message == "Not a Quietly database.")) unobserved = failure.Exception; }
                TaskScheduler.UnobservedTaskException += Watch;
                try
                {
                    AbandonFailingScan(store);
                    for (int round = 0; round < 3; round++) { GC.Collect(); GC.WaitForPendingFinalizers(); }
                    Require(unobserved is null, "A released scan's failure reached the unobserved-task handler: " + unobserved);
                }
                finally { TaskScheduler.UnobservedTaskException -= Watch; }
            });

            await run("the engine session releases every owner past a failure, pages gain groups within a byte budget and reads a portable manifest", async () =>
            {
                int released = 0;
                ValueTask Release() { released++; return ValueTask.CompletedTask; }
                await EngineSession.ReleaseAllAsync([]);
                await EngineSession.ReleaseAllAsync([Release, Release]);
                Require(released == 2, "A release step was skipped");
                var first = new InvalidOperationException("first"); var second = new IOException("second");
                Exception? single = null;
                try { await EngineSession.ReleaseAllAsync([() => throw first, Release]); } catch (Exception error) { single = error; }
                Require(ReferenceEquals(single, first) && released == 3, "One failure was not rethrown as itself after every step: " + single);
                AggregateException? several = null;
                try { await EngineSession.ReleaseAllAsync([() => throw first, Release, () => throw second]); } catch (AggregateException error) { several = error; }
                Require(several is not null && several.InnerExceptions.SequenceEqual(new Exception[] { first, second }) && released == 4, "Two failures were not rethrown together: " + several);

                var groups = Enumerable.Range(0, 3).Select(index => new GainGroup("k" + index, 1, 1, 0)).ToArray();
                int size = JsonSerializer.SerializeToUtf8Bytes(groups[0]).Length + 1;
                var report = new GainReport(new { Invocations = 3 }, groups);
                JsonElement Page(int offset, int budget, out bool complete) => JsonSerializer.SerializeToElement(EngineSession.GainPage(report, "r", offset, budget, out complete));
                var split = Page(0, 4096 + 2 * size, out bool done);
                Require(!done && Fields(split, "GroupsComplete", "ReportId", "After") == "false,\"r\",2" && split.GetProperty("Groups").GetArrayLength() == 2, "Budget split: " + split);
                var exact = Page(2, 4096 + size, out done);
                Require(done && Fields(exact, "GroupsComplete", "ReportId", "After") == "true,null,null" && exact.GetProperty("Groups").GetArrayLength() == 1, "Exact budget: " + exact);
                var empty = Page(3, 4096 + size, out done);
                Require(done && empty.GetProperty("Groups").GetArrayLength() == 0 && empty.GetProperty("Report").GetProperty("Invocations").GetInt32() == 3, "Final cursor: " + empty);
                await Throws("GainGroupTooLarge", () => Task.FromResult(Page(0, 4096 + size - 1, out _)));
                await Throws("InvalidGainGroupCursor", () => Task.FromResult(Page(-1, 4096 + size, out _)));
                await Throws("InvalidGainGroupCursor", () => Task.FromResult(Page(4, 4096 + size, out _)));
                var capped = new GainReport(new { }, Enumerable.Range(0, 130).Select(index => new GainGroup("k" + index, 1, 1, 0)).ToArray());
                Require(JsonSerializer.SerializeToElement(EngineSession.GainPage(capped, "c", 0, int.MaxValue, out _)).GetProperty("Groups").GetArrayLength() == 128, "A page held more than 128 groups");

                using var portable = JsonDocument.Parse("{}");
                using var targeted = JsonDocument.Parse("{\"RuntimeIdentifier\":\"linux-x64\"}");
                Require(EngineSession.BuildRuntime(portable.RootElement) == "portable" && EngineSession.BuildRuntime(targeted.RootElement) == "linux-x64", "Build runtime");
            });
        }
        finally { try { Directory.Delete(directory, true); } catch (IOException) { } }
    }

    /// <summary>Releases a scan of a foreign file and waits for its failure without observing it; nothing keeps the scan alive afterwards.</summary>
    /// <param name="store">Store over a file that is not a Quietly database.</param>
    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]
    private static void AbandonFailingScan(MeasurementStore store)
    {
        var job = new EngineSession.GainJob(store, new GainSelection(0, long.MaxValue));
        job.Dispose();
        Require(((IAsyncResult)job.Task).AsyncWaitHandle.WaitOne(Bound) && job.Task.IsFaulted, "The scan of a foreign file did not fail");
    }

    /// <summary>The arguments that start this assembly in one stub mode.</summary>
    private static object[] Arguments(string mode) => [.. EngineCaseHost.PrefixArguments, EngineDiagnosticsCases.StubArgument, mode];

    /// <summary>A JSON start request of the stub child.</summary>
    private static object Start(string id, string mode, bool keepInputOpen, int success) => new
    {
        Action = "start", InvocationId = id, FilePath = EngineCaseHost.FileName, ArgumentList = Arguments(mode), WorkingDirectory = Path.GetTempPath(),
        Environment = new Dictionary<string, string?>(), Transport = "Pipe", Columns = 80, Rows = 24, TimeoutSeconds = 30.0, SuccessExitCodes = new[] { success },
        KeepInputOpen = keepInputOpen,
    };

    /// <summary>Sends one JSON request with the protocol version and a request identity.</summary>
    private static Task<LocalEngineReply> Send(InProcessEngine engine, object request, byte[]? payload = null)
    {
        var header = JsonSerializer.SerializeToElement(request).EnumerateObject().ToDictionary(property => property.Name, property => (object)property.Value);
        header["Version"] = 1; header["RequestId"] = "q";
        return engine.RequestAsync(JsonSerializer.SerializeToUtf8Bytes(header), payload ?? []).WaitAsync(Bound);
    }

    /// <summary>A JSON request with some fields replaced or added.</summary>
    private static Dictionary<string, object?> With(object request, params (string Name, object? Value)[] changes)
    {
        var fields = JsonSerializer.SerializeToElement(request).EnumerateObject().ToDictionary(property => property.Name, property => (object?)property.Value);
        foreach (var (name, value) in changes) fields[name] = value;
        return fields;
    }

    /// <summary>Reads blocks until the child completed; returns both streams and the last execution snapshot.</summary>
    /// <param name="next">Reads the next block of an invocation.</param>
    /// <param name="id">Invocation identity.</param>
    /// <param name="primary">Name of the main output stream.</param>
    private static async Task<(string Stdout, string Stderr, JsonElement Execution)> DrainAsync(Func<string, Task<LocalEngineReply>> next, string id, string primary = "stdout")
    {
        var stdout = new MemoryStream(); var stderr = new MemoryStream();
        for (int read = 0; read < 10000; read++)
        {
            var reply = await next(id).WaitAsync(Bound);
            var data = Data(reply);
            string? stream = data.GetProperty("Stream").GetString();
            if (stream == primary) stdout.Write(reply.Payload); else if (stream == "stderr") stderr.Write(reply.Payload);
            if (data.GetProperty("Completed").GetBoolean())
                return (Encoding.UTF8.GetString(stdout.ToArray()), Encoding.UTF8.GetString(stderr.ToArray()), data.GetProperty("Execution").Clone());
        }
        throw new Exception("The child never completed");
    }

    /// <summary>The reply header, whether the engine serialized it or kept it as an object.</summary>
    private static JsonElement Header(LocalEngineReply reply) =>
        reply.HeaderJson is { } json ? JsonDocument.Parse(json).RootElement.Clone() : JsonSerializer.SerializeToElement(reply.Header);

    /// <summary>The data of a successful reply.</summary>
    private static JsonElement Data(LocalEngineReply reply)
    {
        var header = Ok(reply);
        return header.TryGetProperty("Data", out var data) ? data : default;
    }

    /// <summary>Requires a successful reply.</summary>
    private static JsonElement Ok(LocalEngineReply reply)
    {
        var header = Header(reply);
        Require(header.GetProperty("Ok").GetBoolean(), "Refused: " + header);
        return header;
    }

    /// <summary>Requires a refusal with a message, an exception type, or both.</summary>
    private static void Fails(LocalEngineReply reply, string? message, string? code = null)
    {
        var header = Header(reply);
        Require(!header.GetProperty("Ok").GetBoolean(), "Accepted: " + header);
        var error = header.GetProperty("Error");
        Require((message is null || error.GetProperty("Message").GetString() == message) && (code is null || error.GetProperty("Code").GetString() == code), "Error: " + error);
    }

    /// <summary>Renders named properties as raw JSON, comma-separated.</summary>
    private static string Fields(JsonElement element, params string[] names) => string.Join(",", names.Select(name => element.GetProperty(name).GetRawText()));

    /// <summary>Requires a call to throw an invalid-data error with one stable message.</summary>
    private static async Task Throws(string message, Func<Task> action)
    {
        try { await action(); }
        catch (InvalidDataException error) when (error.Message == message) { return; }
        throw new Exception("Expected " + message);
    }

    /// <summary>Requires a call on a disposed engine to throw.</summary>
    private static async Task Disposed(Func<Task> action)
    {
        try { await action(); }
        catch (ObjectDisposedException) { return; }
        throw new Exception("A disposed engine answered");
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }
}
