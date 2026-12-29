using System.Collections;
using System.Diagnostics;
using System.Globalization;
using System.Management.Automation;

namespace Quietly.Cmdlets;

/// <summary>Caller-chosen options of one offline replay; every value is validated by <see cref="Parse"/> or by cmdlet binding.</summary>
internal sealed class RecallReplayOptions
{
    /// <summary>Streaming callbacks receiving each event and the fresh runtime.</summary>
    public ScriptBlock[]? OnOutput { get; init; }
    /// <summary>Callbacks for retained stdout events.</summary>
    public ScriptBlock[]? OnStdOut { get; init; }
    /// <summary>Callbacks for retained stderr events.</summary>
    public ScriptBlock[]? OnStdErr { get; init; }
    /// <summary>Completion callbacks.</summary>
    public ScriptBlock[]? OnComplete { get; init; }
    /// <summary>Caller-local delivery projection.</summary>
    public ScriptBlock? Projection { get; init; }
    /// <summary>Caller-owned business value.</summary>
    public object? Data { get; init; }
    /// <summary>Caller-owned auxiliary state.</summary>
    public Hashtable State { get; init; } = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>Exact name of the stdout encoding override, or null to keep the captured setting.</summary>
    public string? StdOutEncoding { get; init; }
    /// <summary>Exact name of the stderr encoding override, or null to keep the captured setting.</summary>
    public string? StdErrEncoding { get; init; }
    /// <summary>True when a delimiter override was supplied, even a null or empty one (which clears framing).</summary>
    public bool RecordDelimiterBound { get; init; }
    /// <summary>Delimiter override, LF or CRLF; null or empty clears framing.</summary>
    public string? RecordDelimiter { get; init; }
    /// <summary>Record byte override, or null.</summary>
    public int? RecordByte { get; init; }
    /// <summary>Positive framing budget override, or null.</summary>
    public int? MaxRecordBytes { get; init; }
    /// <summary>Explicitly accepts missing intervals.</summary>
    public bool AllowPartial { get; init; }

    /// <summary>Builds options from the validated facade replay hashtable.</summary>
    /// <param name="values">Caller-local analysis and callback overrides.</param>
    /// <exception cref="InvalidOperationException">A stable code when a value has the wrong type or range.</exception>
    public static RecallReplayOptions Parse(Hashtable values)
    {
        // A missing key reads as null.
        object? Raw(string name) => QuietRuntime.Unwrap(values[name]);
        ScriptBlock? Block(string name) => Raw(name) switch { null => null, ScriptBlock block => block, _ => throw new InvalidOperationException("CallbackMustBeScriptBlock") };
        ScriptBlock[]? Handlers(string name) => Raw(name) is { } value ? QuietRuntime.NormalizeHandlers(value) : null;
        string? Encoding(string name) => Raw(name) is { } value ? StreamEncodings.Canonical(InvariantText.Of(value)) ?? throw new InvalidOperationException("RecallModeInvalid: " + name) : null;
        string? both = Encoding("Encoding");
        int? budget = null;
        if (Raw("MaxRecordBytes") is { } size)
        {
            long parsed;
            try { parsed = Convert.ToInt64(size, CultureInfo.InvariantCulture); } catch (Exception) { throw new InvalidOperationException("RecallMaxRecordBytesInvalid"); }
            if (parsed < 1 || parsed > int.MaxValue) throw new InvalidOperationException("RecallMaxRecordBytesInvalid");
            budget = (int)parsed;
        }
        return new RecallReplayOptions
        {
            OnOutput = Handlers("OnOutput"), OnStdOut = Handlers("OnStdOut"), OnStdErr = Handlers("OnStdErr"), OnComplete = Handlers("OnComplete"), Projection = Block("Projection"),
            Data = values["Data"],
            State = Raw("State") switch { null => new Hashtable(StringComparer.OrdinalIgnoreCase), Hashtable table => table, _ => throw new InvalidOperationException("RecallStateMustBeHashtable") },
            StdOutEncoding = Encoding("StdOutEncoding") ?? both, StdErrEncoding = Encoding("StdErrEncoding") ?? both,
            RecordDelimiterBound = values.ContainsKey("RecordDelimiter"),
            RecordDelimiter = Raw("RecordDelimiter") is { } delimiter ? Convert.ToString(delimiter, CultureInfo.InvariantCulture) : null,
            RecordByte = Raw("RecordByte") is { } recordByte ? RecordFraming.ByteValue(recordByte) : null,
            MaxRecordBytes = budget,
            AllowPartial = values.ContainsKey("AllowPartial") && LanguagePrimitives.IsTrue(values["AllowPartial"]),
        };
    }
}

/// <summary>Reanalyzes retained bytes locally through the same stream pipeline as live calls, without executing anything.</summary>
internal static class RecallReplayer
{
    /// <summary>Replays a capture and builds the local result envelope.</summary>
    /// <param name="host">Cmdlet that owns the runtime factory and the caller's location.</param>
    /// <param name="capture">Immutable retained evidence.</param>
    /// <param name="native">Original native execution snapshot when known, otherwise the capture's source status is used.</param>
    /// <param name="options">Validated replay options.</param>
    /// <exception cref="InvalidOperationException"><c>PartialRecallRequiresAllowPartial</c> or <c>RecallAnalysisCallbackRequired</c>.</exception>
    public static PSObject Replay(RuntimeCmdlet host, RecallCapture capture, object? native, RecallReplayOptions options)
    {
        if (!capture.CaptureComplete && !options.AllowPartial) throw new InvalidOperationException("PartialRecallRequiresAllowPartial");
        Hashtable request = BuildRequest(capture, options);
        if (!QuietRuntime.HasAnalysisCallback(request)) throw new InvalidOperationException("RecallAnalysisCallbackRequired");
        QuietRuntime runtime = host.CreateRuntime(request, QuietCallState.Current, QuietSession.SessionId, capture);
        var watch = Stopwatch.StartNew();
        var allocation = new AllocationMeter();
        long cursor = 0, consumed = 0, count = 0;
        bool readComplete = true;
        QuietCallState.RecallDepth++;
        try
        {
            foreach (RecallEvent evt in capture.Events)
            {
                runtime.CurrentRecallGap = null;
                if (evt.ObservedOffset != cursor)
                {
                    runtime.CurrentRecallGap = new RecallGap(cursor, evt.ObservedOffset - cursor);
                    DisposeStreams(runtime);
                }
                runtime.CurrentRecallEvent = evt;
                runtime.StreamBlock(evt.Stream, evt.Bytes);
                cursor = evt.ObservedOffset + evt.ByteCount;
                consumed += evt.ByteCount;
                count++;
            }
            runtime.CurrentRecallEvent = null;
            // A trailing gap leaves the last fragments unterminated: they are dropped with the runtime, never flushed as records.
            if (cursor == capture.ReceivedBytes) runtime.CompleteStreams();
            runtime.CompleteAnalysis();
        }
        catch (Exception error) when (error is not PipelineStoppedException)
        {
            readComplete = false;
            runtime.AnalysisComplete = false;
            runtime.Errors.Add(new Hashtable(StringComparer.OrdinalIgnoreCase) { ["Code"] = "RecallReadFailed", ["Phase"] = "Recall", ["Message"] = error.Message });
            if (!runtime.CompleteInvoked) runtime.CompleteAnalysis();
        }
        finally { QuietCallState.RecallDepth--; }
        runtime.MaskErrors();
        bool analysisComplete = runtime.AnalysisComplete && capture.CaptureComplete && capture.SourceComplete && readComplete;
        object? original = native is not null && PSObject.AsPSObject(native).Properties["Execution"] is { } property ? property.Value : capture.SourceStatus;
        object? execution = CallerMetadata.Freeze(new Hashtable { ["State"] = "Finalized", ["Kind"] = "Recall", ["ElapsedMs"] = watch.Elapsed.TotalMilliseconds, ["Native"] = null, ["Original"] = original }, MetadataAdapter.Instance);
        object? completeness = CallerMetadata.Freeze(new Hashtable { ["Source"] = capture.SourceComplete && capture.CaptureComplete && readComplete, ["Analysis"] = analysisComplete }, MetadataAdapter.Instance);
        return Envelope(runtime, request, capture, execution, completeness, count, consumed, allocation.Stop());
    }

    /// <summary>Starts from the captured settings and applies only the explicit overrides.</summary>
    private static Hashtable BuildRequest(RecallCapture capture, RecallReplayOptions options)
    {
        var request = new Hashtable(StringComparer.OrdinalIgnoreCase)
        {
            ["AsObject"] = true, ["Data"] = options.Data, ["State"] = options.State,
            ["StdOutEncoding"] = capture.Settings.StdOutEncoding, ["StdErrEncoding"] = capture.Settings.StdErrEncoding,
            ["MaxRecordBytes"] = capture.Settings.MaxRecordBytes, ["MaxItems"] = 20, ["MaxOutputBytes"] = 4096,
        };
        if (options.StdOutEncoding is not null) request["StdOutEncoding"] = options.StdOutEncoding;
        if (options.StdErrEncoding is not null) request["StdErrEncoding"] = options.StdErrEncoding;
        if (options.MaxRecordBytes is { } budget) request["MaxRecordBytes"] = budget;
        ApplyFraming(request, capture.Settings, options);
        if (options.OnOutput is not null) request["OnOutput"] = options.OnOutput;
        if (options.OnStdOut is not null) request["OnStdOut"] = options.OnStdOut;
        if (options.OnStdErr is not null) request["OnStdErr"] = options.OnStdErr;
        if (options.OnComplete is not null) request["OnComplete"] = options.OnComplete;
        if (options.Projection is not null) request["Projection"] = options.Projection;
        return request;
    }

    /// <summary>Frames the replay as the capture was framed, unless the caller overrides it.</summary>
    /// <param name="request">Replay request, with its final stream modes.</param>
    /// <param name="settings">Framing stored with the capture.</param>
    /// <param name="options">Caller overrides.</param>
    /// <exception cref="InvalidOperationException">RecordFramingConflict, RecallRecordDelimiterUnsupported, or a code of <see cref="RecordFraming"/>.</exception>
    private static void ApplyFraming(Hashtable request, RecallAnalysisSettings settings, RecallReplayOptions options)
    {
        string? name = string.IsNullOrEmpty(options.RecordDelimiter) ? null : RecordFraming.DelimiterName(options.RecordDelimiter);
        if (name is not null && options.RecordByte is not null) throw new InvalidOperationException("RecordFramingConflict: use -RecordDelimiter or -RecordByte, not both.");
        if (options.RecordByte is { } chosen) request["RecordByte"] = chosen;
        else if (options.RecordDelimiterBound)
        {
            // A null or empty override clears the framing of the capture.
            if (name is not null) request["RecordDelimiter"] = name;
        }
        else if (settings.RecordByte is { } stored) request["RecordByte"] = stored;
        else if (settings.RecordDelimiter is { } characters)
            // An older capture can hold any text; only the two line endings still frame records.
            request["RecordDelimiter"] = RecordFraming.NameOf(characters) ?? throw new InvalidOperationException("RecallRecordDelimiterUnsupported: replay with -RecordDelimiter LF or CRLF, -RecordByte, or a null -RecordDelimiter.");
        if (RecordFraming.ByteOf(request) is { } value) RecordFraming.RequireBytesMode(value, InvariantText.Of(request["StdOutEncoding"]), InvariantText.Of(request["StdErrEncoding"]));
    }

    /// <summary>Drops every partial decoder and framer so framing restarts after a gap; a dropped one holds no resource worth releasing.</summary>
    private static void DisposeStreams(QuietRuntime runtime) { runtime.TextStreams.Clear(); runtime.ByteStreams.Clear(); }

    private static PSObject Envelope(QuietRuntime runtime, Hashtable request, RecallCapture capture, object? execution, object? completeness, long count, long consumed, object? allocation)
    {
        var truncation = new PSObject();
        truncation.Properties.Add(new PSNoteProperty("Applied", !capture.CaptureComplete));
        truncation.Properties.Add(new PSNoteProperty("Reasons", capture.CaptureComplete ? Array.Empty<object>() : new object[] { "RecallRangesOmitted" }));
        var cursor = new PSObject();
        cursor.Properties.Add(new PSNoteProperty("Events", count));
        cursor.Properties.Add(new PSNoteProperty("Bytes", consumed));
        cursor.Properties.Add(new PSNoteProperty("DeclaredIgnoredSequences", runtime.IgnoredSequences.OrderBy(sequence => sequence).Cast<object>().ToArray()));
        var measurement = new PSObject();
        foreach ((string name, object? value) in new (string, object?)[] { ("Status", "LocalAnalysis"), ("OutputBytes", null), ("OutputTokens", null), ("ReductionBytes", null), ("StorageError", null), ("Allocation", allocation) })
            measurement.Properties.Add(new PSNoteProperty(name, value));
        var result = new PSObject();
        foreach ((string name, object? value) in new (string, object?)[]
        {
            ("SchemaVersion", 1), ("Summary", "Retained native output reanalyzed locally."), ("Outcome", runtime.AnalysisComplete ? "Success" : "Failed"), ("Data", runtime.Data),
            ("ExitCode", capture.SourceStatus?.ExitCode), ("RequestedExitCode", null),
            ("InvocationId", runtime.InvocationId), ("Context", runtime.Context), ("Error", runtime.Errors.ToArray()), ("Truncation", truncation),
            ("Cursor", cursor), ("Measurement", measurement), ("Deliveries", new List<object>()),
            ("Internal", new Hashtable(StringComparer.OrdinalIgnoreCase) { ["Sources"] = new System.Collections.Specialized.OrderedDictionary(), ["Request"] = request, ["Administrative"] = true, ["Offline"] = true }),
        })
            result.Properties.Add(new PSNoteProperty(name, value));
        ResultMethods.Attach(result);
        FinalProperties.Set(result, "Execution", execution);
        FinalProperties.Set(result, "Completeness", completeness);
        FinalProperties.Set(result, "Recall", capture);
        return result;
    }
}

/// <summary>Reanalyzes retained bytes locally without native execution or telemetry writes.</summary>
[Cmdlet(VerbsLifecycle.Invoke, "QuietRecall", DefaultParameterSetName = "Input")]
public sealed class InvokeQuietRecallCommand : DeliveryCmdlet
{
    /// <summary>Native result or capture.</summary>
    [Parameter(Mandatory = true, Position = 0, ParameterSetName = "Input")]
    public object? InputObject { get; set; }
    /// <summary>Opens a durable identity instead of an in-memory object.</summary>
    [Parameter(Mandatory = true, ParameterSetName = "Id")]
    public string RecallId { get; set; } = null!;
    /// <summary>Explicit durable store root.</summary>
    [Parameter(ParameterSetName = "Id")]
    public string? RecallRoot { get; set; }
    /// <summary>One or more streaming callbacks receiving event and fresh runtime.</summary>
    [Parameter] public ScriptBlock[]? OnOutput { get; set; }
    /// <summary>One or more callbacks receiving only stdout events.</summary>
    [Parameter] public ScriptBlock[]? OnStdOut { get; set; }
    /// <summary>One or more callbacks receiving only stderr events.</summary>
    [Parameter] public ScriptBlock[]? OnStdErr { get; set; }
    /// <summary>One or more completion callbacks, run in order.</summary>
    [Parameter] public ScriptBlock[]? OnComplete { get; set; }
    /// <summary>Caller-owned fresh business state.</summary>
    [Parameter] public object? Data { get; set; }
    /// <summary>Caller-owned fresh auxiliary state.</summary>
    [Parameter] public Hashtable State { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>Optional encoding override of both streams; the option of one stream wins.</summary>
    [Parameter] [ValidateSet(typeof(StreamEncodingNames))] public string? Encoding { get; set; }
    /// <summary>Optional encoding override of stdout and of the terminal stream.</summary>
    [Parameter] [ValidateSet(typeof(StreamEncodingNames))] public string? StdOutEncoding { get; set; }
    /// <summary>Optional encoding override of stderr.</summary>
    [Parameter] [ValidateSet(typeof(StreamEncodingNames))] public string? StdErrEncoding { get; set; }
    /// <summary>Optional record delimiter override, LF or CRLF; null or empty clears framing.</summary>
    [Parameter] [AllowNull] public string? RecordDelimiter { get; set; }
    /// <summary>Optional record byte override.</summary>
    [Parameter] [ValidateRange(0, 255)] public int RecordByte { get; set; }
    /// <summary>Optional positive framing budget override.</summary>
    [Parameter] [ValidateRange(1, int.MaxValue)] public int MaxRecordBytes { get; set; }
    /// <summary>Explicitly accepts missing intervals; resets framing at each gap.</summary>
    [Parameter] public SwitchParameter AllowPartial { get; set; }
    /// <summary>Caller-local delivery projection; never persisted or executed during loading.</summary>
    [Parameter] public ScriptBlock? Projection { get; set; }

    /// <inheritdoc />
    protected override void EndProcessing()
    {
        try
        {
            bool byId = ParameterSetName == "Id";
            RecallCapture capture = byId
                ? RecallStore.OpenAsync(RecallCommandSupport.ResolveRoot(RecallRoot, CurrentDirectory), RecallId).GetAwaiter().GetResult()
                : RecallCommandSupport.ResolveCapture(InputObject);
            var options = new RecallReplayOptions
            {
                OnOutput = OnOutput, OnStdOut = OnStdOut, OnStdErr = OnStdErr, OnComplete = OnComplete, Projection = Projection, Data = Data, State = State,
                StdOutEncoding = StreamEncodings.Canonical(StdOutEncoding ?? Encoding), StdErrEncoding = StreamEncodings.Canonical(StdErrEncoding ?? Encoding), RecordDelimiterBound = MyInvocation.BoundParameters.ContainsKey(nameof(RecordDelimiter)),
                RecordDelimiter = RecordDelimiter, RecordByte = MyInvocation.BoundParameters.ContainsKey(nameof(RecordByte)) ? RecordByte : null, MaxRecordBytes = MyInvocation.BoundParameters.ContainsKey(nameof(MaxRecordBytes)) ? MaxRecordBytes : null,
                AllowPartial = AllowPartial,
            };
            // InputObject is null in the Id parameter set, where the capture's own source status is the original.
            WriteObject(RecallReplayer.Replay(this, capture, InputObject, options));
        }
        catch (Exception error) when (error is not PipelineStoppedException) { FailWith(error); }
    }
}
