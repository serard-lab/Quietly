using System.Collections;
using System.Collections.Specialized;
using System.Diagnostics;
using System.Globalization;
using System.Management.Automation;

namespace Quietly.Cmdlets;

/// <summary>Runs the native process of one invocation, then decodes, frames and dispatches its output.</summary>
public sealed partial class QuietRuntime
{
    /// <summary>Consumes one bounded native frame and dispatches its decoded text; returns the event or null.</summary>
    public object? ReadEvent()
    {
        if (IsRecall) throw new InvalidOperationException("ProcessControlUnavailableDuringRecall");
        if (Completed) return null;
        EngineReply packet = Send(new Hashtable { ["Action"] = "next", ["InvocationId"] = InvocationId }, []);
        object? data = PropertyReader.Get(packet.Header, "Data");
        Execution = PropertyReader.Get(data, "Execution");
        if (LanguagePrimitives.IsTrue(PropertyReader.Get(data, "Completed"))) { Completed = true; Transition("Draining"); return null; }
        if (packet.Payload.Length == 0) return null;
        string stream = InvariantText.Of(Unwrap(PropertyReader.Get(data, "Stream")));
        if (RecallWriter is not null && !RecallSaveFailed)
        {
            try { RecallWriter.AppendAsync(stream, packet.Payload).GetAwaiter().GetResult(); }
            catch (Exception error) { RecallSaveFailed = true; AddError("RecallWriteFailed", "SaveRecall", error.Message); }
        }
        RecallCollector?.Append(stream, packet.Payload);
        return StreamBlock(stream, packet.Payload);
    }

    /// <summary>Shares strict decoding, framing and callback dispatch between live and offline analysis.</summary>
    /// <param name="stream">Native stream name.</param>
    /// <param name="bytes">One transient native block.</param>
    public object? StreamBlock(string stream, byte[] bytes)
    {
        string mode = InvariantText.Of(Unwrap(Request[stream == "stderr" ? "StderrMode" : "StdoutMode"]));
        PSObject evt = NewEvent(stream, mode, bytes, null, bytes.Length);
        if (mode == "Text" && AnalysisComplete)
        {
            try
            {
                if (!TextStreams.TryGetValue(stream, out TextStreamState? processor))
                {
                    string? delimiter = Request.ContainsKey("RecordDelimiter") ? Convert.ToString(QuietRuntime.Unwrap(Request["RecordDelimiter"]), CultureInfo.InvariantCulture) : null;
                    processor = TextStreams[stream] = new TextStreamState(delimiter, Convert.ToInt32(QuietRuntime.Unwrap(Request["MaxRecordBytes"]), CultureInfo.InvariantCulture));
                }
                string text = processor.Decode(bytes);
                evt.Properties["Text"].Value = text;
                if (Request.ContainsKey("RecordDelimiter"))
                {
                    foreach (string record in processor.Frame(text)) DispatchOutput(stream, NewEvent(stream, "Text", null, record, null));
                    return evt;
                }
            }
            catch (Exception error) { AnalysisComplete = false; AddError("DecodeOrFramingFailed", "Output", error.Message); return null; }
        }
        DispatchOutput(stream, evt);
        return evt;
    }

    /// <summary>Flushes and disposes the shared text decoders after live or offline input.</summary>
    public void CompleteStreams()
    {
        foreach (string stream in new[] { "stdout", "stderr", "terminal" })
        {
            if (!AnalysisComplete) break;
            if (!TextStreams.TryGetValue(stream, out TextStreamState? processor)) continue;
            try
            {
                string tail = processor.Finish();
                if (tail.Length > 0) DispatchOutput(stream, NewEvent(stream, "Text", null, tail, null));
            }
            catch (Exception error) { AnalysisComplete = false; AddError("DecodeIncomplete", "Drain", error.Message); }
        }
        foreach (TextStreamState processor in TextStreams.Values) processor.Dispose();
    }

    /// <summary>Runs the shared completion callback once with allocation accounting.</summary>
    public void CompleteAnalysis()
    {
        if (!Request.ContainsKey("OnComplete")) return;
        var watch = Stopwatch.StartNew();
        var allocation = new AllocationMeter();
        try
        {
            if (CompleteInvoked) throw new InvalidOperationException("CompleteAlreadyInvoked");
            CompleteInvoked = true;
            (bool has, object? value) = Callback(Request["OnComplete"], [this], false);
            if (has) Data = value;
        }
        catch (Exception error) { AnalysisComplete = false; AddError("CompleteCallbackFailed", "Complete", error.Message); }
        finally { CompleteAllocation = allocation.Stop(); CallbackMs += watch.Elapsed.TotalMilliseconds; }
    }

    /// <summary>Drives the separate native process without retaining its streams.</summary>
    internal void RunNative()
    {
        Hashtable request = Request;
        string workingDirectory = Path.GetFullPath(Convert.ToString(QuietRuntime.Unwrap(request["WorkingDirectory"]), CultureInfo.InvariantCulture)!);
        object[] size = ((IEnumerable)request["TerminalSize"]!).Cast<object>().ToArray();
        var start = new Hashtable
        {
            ["Action"] = "start", ["InvocationId"] = InvocationId, ["FilePath"] = request["FilePath"],
            ["ArgumentList"] = NativeCommandLine.Arguments(request["ArgumentList"]),
            ["WorkingDirectory"] = workingDirectory, ["Environment"] = request["Environment"], ["Transport"] = request["Transport"],
            ["Columns"] = Convert.ToInt32(Unwrap(size[0]), CultureInfo.InvariantCulture), ["Rows"] = Convert.ToInt32(Unwrap(size[1]), CultureInfo.InvariantCulture),
            ["TimeoutSeconds"] = Convert.ToDouble(QuietRuntime.Unwrap(request["TimeoutSeconds"]), CultureInfo.InvariantCulture),
            ["SuccessExitCodes"] = ((IEnumerable)request["SuccessExitCodes"]!).Cast<object>().ToArray(),
            ["KeepInputOpen"] = request.ContainsKey("InputBytes") || request.ContainsKey("InputText") || request.ContainsKey("Interaction"),
            ["PrepareMeasurements"] = PrepareMeasurements,
        };
        if (request.ContainsKey("InputPath"))
        {
            string inputPath = Path.GetFullPath(Convert.ToString(QuietRuntime.Unwrap(request["InputPath"]), CultureInfo.InvariantCulture)!, workingDirectory);
            if (PathGuard.HasLinkedAncestor(inputPath)) throw new InvalidOperationException("QuietInputPathLinkRejected");
            start["InputPath"] = inputPath;
        }
        start["ReadBlockBytes"] = Convert.ToInt32(QuietRuntime.Unwrap(request["ReadBlockBytes"]), CultureInfo.InvariantCulture);
        start["DrainTimeoutSeconds"] = Convert.ToDouble(QuietRuntime.Unwrap(request["DrainTimeoutSeconds"]), CultureInfo.InvariantCulture);
        StartState = "StartRequested";
        Send(start, []);
        NativeStarted = true;
        StartState = "StartAcknowledged";
        if (request.ContainsKey("InputBytes")) { WriteBytes(LanguagePrimitives.ConvertTo<byte[]>(request["InputBytes"])); CompleteInput(); }
        else if (request.ContainsKey("InputText")) { WriteText(InvariantText.Of(QuietRuntime.Unwrap(request["InputText"]))); CompleteInput(); }
        else if (request.ContainsKey("Interaction"))
        {
            try
            {
                if (Unwrap(request["Interaction"]) is not ScriptBlock interaction) throw new InvalidOperationException("InteractionMustBeScriptBlock");
                if (interaction.Invoke(this).Count > 0) throw new InvalidOperationException("InteractionUnexpectedOutput");
            }
            catch (Exception error)
            {
                AnalysisComplete = false;
                AddError("InteractionFailed", "Interaction", error.Message);
                Cancel();
            }
        }
        bool cancelled = false;
        while (!Completed)
        {
            if (!cancelled && (WatchCancellation?.Invoke() == true || CancellationRequested(request)))
            {
                Cancel();
                cancelled = true;
            }
            ReadEvent();
        }
        CompleteStreams();
        object? execution = Execution;
        Sources[InvocationId] = new OrderedDictionary
        {
            ["InvocationId"] = InvocationId, ["Role"] = request["Role"],
            ["StdoutBytesRead"] = PropertyReader.Get(execution, "StdoutBytesRead"), ["StderrBytesRead"] = PropertyReader.Get(execution, "StderrBytesRead"),
            ["TerminalBytesRead"] = PropertyReader.Get(execution, "TerminalBytesRead"), ["StdinBytesWritten"] = PropertyReader.Get(execution, "StdinBytesWritten"),
            ["Complete"] = PropertyReader.Get(execution, "SourceComplete"),
        };
        Transition("Completing");
        CompleteAnalysis();
    }

    /// <summary>Builds the transient event object handed to output callbacks.</summary>
    private static PSObject NewEvent(string stream, string kind, byte[]? bytes, string? text, int? byteCount)
    {
        var evt = new PSObject();
        evt.Properties.Add(new PSNoteProperty("Stream", stream));
        evt.Properties.Add(new PSNoteProperty("Kind", kind));
        evt.Properties.Add(new PSNoteProperty("Bytes", bytes));
        evt.Properties.Add(new PSNoteProperty("ByteCount", byteCount));
        evt.Properties.Add(new PSNoteProperty("Text", text));
        return evt;
    }

    /// <summary>Dispatches the original event to the general callback and then to the native stream's callback.</summary>
    private void DispatchOutput(string stream, PSObject evt)
    {
        DispatchCallback("OnOutput", evt);
        string? callback = stream switch { "stdout" => "OnStdOut", "stderr" => "OnStdErr", _ => null };
        if (callback is not null) DispatchCallback(callback, evt);
    }

    /// <summary>Invokes one registered callback and records its first analysis failure.</summary>
    private void DispatchCallback(string name, PSObject evt)
    {
        if (!AnalysisComplete || !Request.ContainsKey(name)) return;
        var watch = Stopwatch.StartNew();
        try { Callback(Request[name], [evt, this], true); }
        catch (Exception error)
        {
            AnalysisComplete = false;
            AddError("OutputCallbackFailed", "Output", name == "OnOutput" ? error.Message : name + ": " + error.Message);
        }
        finally { CallbackMs += watch.Elapsed.TotalMilliseconds; }
    }
}
