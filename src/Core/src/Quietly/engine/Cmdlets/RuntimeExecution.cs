using System.Collections;
using System.Collections.Specialized;
using System.Diagnostics;
using System.Globalization;
using System.Management.Automation;
using System.Text;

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
        byte[] block = packet.Payload;
        if (Redaction is { } scope)
        {
            block = MaskBlock(scope, stream, block);
            // The whole block can be the start of a value: it comes back with the bytes that settle it.
            if (block.Length == 0) return null;
        }
        // A redacted call retains what its analysis hands on instead: a value can be registered by the record that shows it.
        else Retain(stream, block);
        object? evt = Analyze(stream, block);
        FlushLog();
        return evt;
    }

    /// <summary>Appends bytes of one stream to the captures of this call, and reports once that the durable one could not be written.</summary>
    /// <param name="stream">Native stream name.</param>
    /// <param name="bytes">Bytes to retain: a native block, or the redacted output of one.</param>
    private void Retain(string stream, byte[] bytes)
    {
        if (RecallWriter is not null && !RecallSaveFailed)
        {
            try { RecallWriter.AppendAsync(stream, bytes).GetAwaiter().GetResult(); }
            catch (Exception error) { RecallSaveFailed = true; AddError("RecallWriteFailed", "SaveRecall", error.Message); }
        }
        RecallCollector?.Append(stream, bytes);
    }

    /// <summary>Hands the log to the operating system after a native block, and reports once that it could not be written.</summary>
    private void FlushLog()
    {
        if (Log is null || LogFailed) return;
        Log.Flush();
        if (Log.Failure is not { } failure) return;
        LogFailed = true;
        AddError("LogFileWriteFailed", "LogFile", failure);
    }

    /// <summary>Runs the output handlers of the call on one framed text record, appends it to the log, then hands it to the callbacks; nothing once the analysis has failed.</summary>
    /// <param name="stream">Native stream name.</param>
    /// <param name="record">Record and the terminator the tool wrote.</param>
    private void DeliverText(string stream, TextRecord record)
    {
        if (!AnalysisComplete) return;
        string text = record.Text;
        if (!Rewrite(stream, ref text)) return;
        if (Redaction is { } scope)
        {
            if (!RedactText(scope, stream, ref text)) return;
            Keep(stream, text);
            Keep(stream, record.Terminator);
        }
        Log?.Text(text, record.Terminator);
        DispatchOutput(stream, NewEvent(stream, "Text", null, text, null));
    }

    /// <summary>Runs the output handlers of the call on one byte record, appends it to the log, then hands it to the callbacks; nothing once the analysis has failed.</summary>
    /// <param name="stream">Native stream name.</param>
    /// <param name="record">Record without its terminator.</param>
    /// <param name="terminator">Record byte that ended it; null for the last record of a stream that no terminator ended.</param>
    private void DeliverBytes(string stream, byte[] record, byte? terminator)
    {
        if (!AnalysisComplete) return;
        if (!Rewrite(stream, ref record)) return;
        if (Redaction is { } scope)
        {
            if (!RedactBytes(scope, stream, ref record)) return;
            Keep(stream, record);
            if (terminator is { } last) Keep(stream, [last]);
        }
        if (terminator is { } ended) Log?.Record(record, ended);
        else Log?.Bytes(record);
        DispatchOutput(stream, NewEvent(stream, "Bytes", record, null, record.Length));
    }

    /// <summary>Shares redaction, strict decoding, framing and callback dispatch between live and offline analysis.</summary>
    /// <param name="stream">Native stream name.</param>
    /// <param name="bytes">One transient native block.</param>
    /// <returns>The event of the block, or null when the analysis failed or the redaction holds the whole block back.</returns>
    public object? StreamBlock(string stream, byte[] bytes)
    {
        if (Redaction is not { } scope) return Analyze(stream, bytes);
        byte[] block = MaskBlock(scope, stream, bytes);
        return block.Length == 0 ? null : Analyze(stream, block);
    }

    /// <summary>Exact name of the encoding of one native stream. The merged terminal stream of a PTY follows stdout.</summary>
    /// <param name="stream">Native stream name.</param>
    private string EncodingName(string stream) => InvariantText.Of(Unwrap(Request[stream == "stderr" ? "StdErrEncoding" : "StdOutEncoding"]));

    /// <summary>Decodes, frames and dispatches one block in which the registered values are already masked.</summary>
    /// <param name="stream">Native stream name.</param>
    /// <param name="bytes">Masked block.</param>
    private object? Analyze(string stream, byte[] bytes)
    {
        Encoding? encoding = StreamEncodings.Text(EncodingName(stream));
        PSObject evt = NewEvent(stream, encoding is null ? "Bytes" : "Text", bytes, null, bytes.Length);
        if (!AnalysisComplete) return evt;
        try
        {
            if (encoding is not null)
            {
                if (!TextStreams.TryGetValue(stream, out TextStreamState? processor))
                    processor = TextStreams[stream] = RecordFraming.TextState(Request, MaxRecordBytes, encoding);
                string text = processor.Decode(bytes);
                evt.Properties["Text"].Value = text;
                if (RecordFraming.Requested(Request))
                {
                    foreach (TextRecord record in processor.Records(text)) DeliverText(stream, record);
                    return evt;
                }
                // The decoded chunk, as the callbacks receive it: a character cut by the block boundary arrives whole with the next one.
                Log?.Text(text, "");
                if (Redaction is not null) Keep(stream, bytes);
            }
            else if (RecordFraming.ByteOf(Request) is { } delimiter)
            {
                // Line endings frame text only: a byte stream is cut on its record byte, or not at all.
                if (!ByteStreams.TryGetValue(stream, out ByteRecordFramer? framer))
                    framer = ByteStreams[stream] = new ByteRecordFramer((byte)delimiter, MaxRecordBytes);
                foreach (byte[] record in framer.Push(bytes)) DeliverBytes(stream, record, (byte)delimiter);
                return evt;
            }
            else
            {
                Log?.Bytes(bytes);
                if (Redaction is not null) Keep(stream, bytes);
            }
        }
        catch (Exception error) { AnalysisComplete = false; AddError("DecodeOrFramingFailed", "Output", error.Message); return null; }
        // The redacted records of one block are one event of its stream in the capture.
        finally { FlushKept(); }
        DispatchOutput(stream, evt);
        return evt;
    }

    /// <summary>Record size limit of this call.</summary>
    private int MaxRecordBytes => Convert.ToInt32(Unwrap(Request["MaxRecordBytes"]), CultureInfo.InvariantCulture);

    /// <summary>Flushes and disposes the shared text decoders after live or offline input.</summary>
    public void CompleteStreams()
    {
        FinishMasking();
        foreach (string stream in new[] { "stdout", "stderr", "terminal" })
        {
            if (!AnalysisComplete) break;
            if (ByteStreams.TryGetValue(stream, out ByteRecordFramer? framer) && framer.Finish() is { } rest) DeliverBytes(stream, rest, null);
            if (!TextStreams.TryGetValue(stream, out TextStreamState? processor)) continue;
            try
            {
                string tail = processor.Finish();
                if (tail.Length > 0) DeliverText(stream, new TextRecord(tail, ""));
            }
            catch (Exception error) { AnalysisComplete = false; AddError("DecodeIncomplete", "Drain", error.Message); }
        }
        foreach (TextStreamState processor in TextStreams.Values) processor.Dispose();
        foreach (ByteRecordFramer framer in ByteStreams.Values) framer.Dispose();
        FlushKept();
        // A redacted capture holds what the analysis handed on: it holds everything only when the analysis reached the end of the streams.
        StreamsAnalyzed = AnalysisComplete;
        FlushLog();
    }

    /// <summary>Runs the completion callbacks once, in order, with allocation accounting; a returned value replaces <see cref="Data"/> for the next one.</summary>
    public void CompleteAnalysis()
    {
        if (!Request.ContainsKey("OnComplete")) return;
        var watch = Stopwatch.StartNew();
        var allocation = new AllocationMeter();
        string? failure = "CompleteAlreadyInvoked";
        if (!CompleteInvoked)
        {
            CompleteInvoked = true;
            failure = RunHandlers("OnComplete", null);
        }
        if (failure is not null) { AnalysisComplete = false; AddError("CompleteCallbackFailed", "Complete", failure); }
        CompleteAllocation = allocation.Stop();
        CallbackMs += watch.Elapsed.TotalMilliseconds;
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

    /// <summary>Hands one event to every block of one handler option and records the first analysis failure.</summary>
    private void DispatchCallback(string name, PSObject evt)
    {
        if (!AnalysisComplete || !Request.ContainsKey(name)) return;
        var watch = Stopwatch.StartNew();
        if (RunHandlers(name, evt) is { } failure) { AnalysisComplete = false; AddError("OutputCallbackFailed", "Output", failure); }
        CallbackMs += watch.Elapsed.TotalMilliseconds;
    }

    /// <summary>Runs the blocks of one handler option in order until one fails; returns the text of that failure, or null.</summary>
    /// <param name="name">Handler option, present in the request.</param>
    /// <param name="evt">Stream event, or null for the completion callbacks, the only ones that may return a value.</param>
    private string? RunHandlers(string name, PSObject? evt)
    {
        int index = 0, count = 1;
        try
        {
            // Read again only when a callback replaced the option, so an event allocates no list of blocks.
            object? option = Request[name];
            if (!handlers.TryGetValue(name, out var read) || !ReferenceEquals(read.Value, option)) handlers[name] = read = (option, NormalizeHandlers(option));
            ScriptBlock[] blocks = read.Blocks;
            for (count = blocks.Length; index < count; index++)
            {
                (bool has, object? value) = Callback(blocks[index], evt is null ? [this] : [evt, this], evt is not null);
                if (has) Data = value;
            }
            return null;
        }
        catch (Exception error)
        {
            // One block keeps the text it always had; several say which one failed.
            string source = count > 1 ? name + "[" + index.ToString(CultureInfo.InvariantCulture) + "]: " : name is "OnStdOut" or "OnStdErr" ? name + ": " : "";
            return source + error.Message;
        }
    }
}
