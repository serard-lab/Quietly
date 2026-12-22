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
            foreach (var (started, completed, lifecycle) in new[] { (true, true, "Completing"), (false, false, "Created"), (true, false, "Running") })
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
                recording.Request = new Hashtable { ["StdoutMode"] = "Bytes" };
                recording.RecallWriter = writer;
                Require(recording.ReadEvent() is not null && recording.RecallSaveFailed && Codes(recording) == "RecallWriteFailed", "A failed recall write was hidden: " + Codes(recording));
                await writer.DisposeAsync();
            }
            finally { if (Directory.Exists(root)) Directory.Delete(root, true); }

            WithRunspace(() =>
            {
                var text = new QuietRuntime { Request = new Hashtable { ["StdoutMode"] = "Text", ["MaxRecordBytes"] = 64 } };
                text.StreamBlock("stdout", [0xE2, 0x82]);
                text.CompleteStreams();
                Require(!text.AnalysisComplete && Codes(text) == "DecodeIncomplete", "A truncated character was accepted: " + Codes(text));
                var twice = new QuietRuntime { Request = new Hashtable { ["Complete"] = ScriptBlock.Create("param($r) 1") } };
                twice.CompleteAnalysis();
                twice.CompleteAnalysis();
                Require(Equals(twice.Data, 1) && !twice.AnalysisComplete && Codes(twice) == "CompleteCallbackFailed", "A second completion ran: " + Codes(twice));
            });
        });

        await run("runtime callbacks name the failing stream, events keep custom objects, and listeners and cancellation tokens are read plainly", () =>
        {
            WithRunspace(() =>
            {
                var failing = new QuietRuntime { Request = new Hashtable { ["StdoutMode"] = "Bytes", ["StdOut"] = ScriptBlock.Create("param($e,$r) throw 'broken'") } };
                failing.StreamBlock("stdout", [1]);
                Require(Message(failing).StartsWith("StdOut: broken", StringComparison.Ordinal), "The failing stream was not named: " + Message(failing));
                var emitting = new QuietRuntime { CollectEvents = true };
                var custom = new PSObject();
                custom.Properties.Add(new PSNoteProperty("A", 1));
                emitting.Emit("custom", custom);
                emitting.Emit("number", PSObject.AsPSObject(5));
                Require(ReferenceEquals(PropertyReader.Get(emitting.Events[0], "Data"), custom) && Equals(PropertyReader.Get(emitting.Events[1], "Data"), 5), "An event value was not normalized");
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
            var settings = RuntimeCmdlet.RecallSettings(new Hashtable { ["StdoutMode"] = "Text", ["StderrMode"] = "Bytes", ["RecordDelimiter"] = ";", ["MaxRecordBytes"] = 5 });
            Require(settings == new RecallAnalysisSettings("Text", "Bytes", ";", 5), "Recall settings: " + settings);
            Require(RuntimeCmdlet.RecallSettings(new Hashtable { ["StdoutMode"] = "Bytes", ["StderrMode"] = "Other", ["MaxRecordBytes"] = 1 }) == new RecallAnalysisSettings("Bytes", "Text", null, 1), "Default recall settings");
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
            InvocationId = "i", Request = new Hashtable { ["StdoutMode"] = "Bytes" },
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
