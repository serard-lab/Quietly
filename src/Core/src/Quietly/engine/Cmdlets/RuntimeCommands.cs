using System.Collections;
using System.Collections.Specialized;
using System.Diagnostics;
using System.Globalization;
using System.Management.Automation;
using System.Text;
using Spectre.Console;

namespace Quietly.Cmdlets;

/// <summary>Caller-local state of one invocation; owns the native event loop, stream decoding and callback dispatch.</summary>
public sealed partial class QuietRuntime
{
    /// <summary>Allowed lifecycle transitions; the lifecycle only moves forward.</summary>
    private static readonly Dictionary<string, string> Transitions = new(StringComparer.Ordinal) { ["Created"] = "Running", ["Running"] = "Draining", ["Draining"] = "Completing", ["Completing"] = "Finalized" };

    /// <summary>Sends one bounded exchange to the engine; replaceable by a session-level Send-QuietRequest function in tests.</summary>
    internal Func<Hashtable, byte[], EngineReply>? Exchange { get; set; }
    /// <summary>Core command executor bound while resolving and running a companion.</summary>
    internal Func<Hashtable, object>? CompanionCommandRunner { get; set; }
    /// <summary>Resolved telemetry policy, copied into native start metadata without business data.</summary>
    internal bool PrepareMeasurements { get; set; }
    /// <summary>Watch cancellation shared by a cycle and any native children it owns.</summary>
    internal Func<bool>? WatchCancellation { get; init; }
    /// <summary>Why this cycle of a repeated call runs and what changed on disk before it; null outside a repetition.</summary>
    public WatchBatch? Watch { get; internal init; }

    /// <summary>Unique identity of this invocation.</summary>
    public string InvocationId { get; internal set; } = "";
    /// <summary>Identity of the enclosing invocation, if any.</summary>
    public string? ParentId { get; internal set; }
    /// <summary>Identity of the outermost invocation.</summary>
    public string RootId { get; internal set; } = "";
    /// <summary>Identity of the PowerShell session.</summary>
    public object? SessionId { get; internal set; }
    /// <summary>Caller-chosen or inherited context label.</summary>
    public object? Context { get; internal set; }
    /// <summary>Validated facade options.</summary>
    public Hashtable Request { get; internal set; } = new();
    /// <summary>Resolved invocation mode shared by every callback.</summary>
    public string Mode { get; internal init; } = "Script";
    /// <summary>Display form of the original native command, when known, with every value redacted so far replaced by its marker.</summary>
    public string? ArgvString
    {
        get => Redaction is { } scope && argv is { } line ? scope.Registry.Mask(line, false) : argv;
        internal init => argv = value;
    }
    /// <summary>Command line as the caller wrote it; read only through <see cref="ArgvString"/>, which masks it.</summary>
    private readonly string? argv;
    /// <summary>Caller-supplied value shared by this invocation's handler, callbacks and listeners.</summary>
    public object? HandlerArguments { get; internal set; }
    /// <summary>Caller-owned business value.</summary>
    public object? Data { get; set; }
    /// <summary>Caller-owned auxiliary state.</summary>
    public object? State { get; set; }
    /// <summary>Current lifecycle state.</summary>
    public string Lifecycle { get; set; } = "Created";
    /// <summary>Last execution snapshot reported by the engine.</summary>
    public object? Execution { get; set; }
    /// <summary>Results of nested invocations.</summary>
    public List<object> Children { get; } = [];
    /// <summary>Measured native sources by invocation id.</summary>
    public OrderedDictionary Sources { get; } = new();
    /// <summary>False once a callback or decoder failed.</summary>
    public bool AnalysisComplete { get; set; } = true;
    /// <summary>Diagnostics accumulated during the call.</summary>
    public List<object> Errors { get; } = [];
    /// <summary>Time spent in caller callbacks, in milliseconds.</summary>
    public double CallbackMs { get; set; }
    /// <summary>Allocation measured around the completion callback.</summary>
    public object? CompleteAllocation { get; set; }
    /// <summary>True once the engine acknowledged the start.</summary>
    public bool NativeStarted { get; set; }
    /// <summary>NotStarted, StartRequested or StartAcknowledged.</summary>
    public string StartState { get; set; } = "NotStarted";
    /// <summary>True once the completion callback ran.</summary>
    public bool CompleteInvoked { get; set; }
    /// <summary>True once input was closed.</summary>
    public bool InputClosed { get; set; }
    /// <summary>True once the engine reported the end of the native process.</summary>
    public bool Completed { get; set; }
    /// <summary>Registered handler that serves this call, if any.</summary>
    public object? Handler { get; set; }
    /// <summary>Per-stream decoders and framers.</summary>
    public Dictionary<string, TextStreamState> TextStreams { get; } = new(StringComparer.Ordinal);
    /// <summary>Per-stream framers of byte records.</summary>
    public Dictionary<string, ByteRecordFramer> ByteStreams { get; } = new(StringComparer.Ordinal);
    /// <summary>In-memory recall collector.</summary>
    public RecallCollector? RecallCollector { get; set; }
    /// <summary>Durable recall writer.</summary>
    public RecallJournalWriter? RecallWriter { get; set; }
    /// <summary>True once a durable recall write failed.</summary>
    public bool RecallSaveFailed { get; set; }
    /// <summary>Destination of -LogFile: opened by this call, or the caller's while a handler serves it through this call.</summary>
    internal RecordLog? Log { get; set; }
    /// <summary>The log this call opened, which it alone closes; null when it writes to its caller's log or to none.</summary>
    internal RecordLog? OwnedLog { get; set; }
    /// <summary>True once this call reported that its log could not be written.</summary>
    public bool LogFailed { get; private set; }
    /// <summary>True when the runtime replays retained bytes instead of running a process.</summary>
    public bool IsRecall { get; internal init; }
    /// <summary>Retained event being replayed.</summary>
    public object? CurrentRecallEvent { get; set; }
    /// <summary>Gap preceding the replayed event.</summary>
    public object? CurrentRecallGap { get; set; }
    /// <summary>Capture being replayed.</summary>
    public object? Recall { get; set; }
    /// <summary>Sequences the analysis declared ignored.</summary>
    public HashSet<long> IgnoredSequences { get; } = [];
    /// <summary>Observers invoked synchronously by <see cref="Emit"/>, in order; empty unless the caller passed -Listeners.</summary>
    public ScriptBlock[] Listeners { get; internal set; } = [];
    /// <summary>True when the caller lifted the output budgets with -NoBudget: a handler then projects nothing away, and lists what it would summarize.</summary>
    /// <remarks>True in the call that carries the option and in the calls a handler makes to serve it.</remarks>
    public bool NoBudget { get; internal set; }
    /// <summary>True only when this invocation explicitly requests in-memory business-event collection.</summary>
    public bool CollectEvents { get; internal set; }
    /// <summary>Type/Data events explicitly collected by -CollectEvents; otherwise remains empty.</summary>
    public List<object?> Events { get; } = [];
    /// <summary>Indexes into <see cref="Listeners"/> that failed and are skipped for the remainder of this call.</summary>
    private HashSet<int>? disabledListeners;
    /// <summary>Blocks of each event handler option with the <see cref="Request"/> value they were read from.</summary>
    private readonly Dictionary<string, (object? Value, ScriptBlock[] Blocks)> handlers = new(StringComparer.Ordinal);
    /// <summary>Live presentation frame when enabled by the invocation policy.</summary>
    public QuietUiRenderer? Ui { get; internal set; }

    /// <summary>Runs a companion probe or complementary command and returns its caller-local execution result.</summary>
    /// <param name="command">Exact Arguments and native Options, including the analysis scriptblocks.</param>
    public object InvokeCompanionCommand(Hashtable command)
    {
        if (CompanionCommandRunner is not { } run || !ReferenceEquals(QuietCallState.Current, this))
            throw new InvalidOperationException("CompanionCommandUnavailable");
        return run(command);
    }

    /// <summary>Moves the lifecycle forward; any other transition is rejected.</summary>
    /// <param name="next">Running, Draining, Completing or Finalized.</param>
    public void Transition(string next)
    {
        if (!Transitions.TryGetValue(Lifecycle, out string? allowed) || !string.Equals(allowed, next, StringComparison.Ordinal))
            throw new InvalidOperationException("InvalidLifecycleTransition: " + Lifecycle + " -> " + next);
        Lifecycle = next;
    }

    /// <summary>Writes bytes to the native input in bounded blocks.</summary>
    /// <param name="bytes">Explicit input bytes.</param>
    public void WriteBytes(byte[] bytes)
    {
        if (IsRecall) throw new InvalidOperationException("ProcessInputUnavailableDuringRecall");
        if (InputClosed) throw new InvalidOperationException("InputAlreadyClosed");
        for (int offset = 0; offset < bytes.Length;)
        {
            int count = Math.Min(ProtocolSpecification.BlockSize, bytes.Length - offset);
            byte[] block = new byte[count];
            Array.Copy(bytes, offset, block, 0, count);
            while (true)
            {
                object? data = PropertyReader.Get(Send(new Hashtable { ["Action"] = "input", ["InvocationId"] = InvocationId }, block).Header, "Data");
                if (LanguagePrimitives.IsTrue(PropertyReader.Get(data, "Accepted"))) break;
                // A closed input can never accept the block; waiting for output events would only delay the error.
                if (LanguagePrimitives.IsTrue(PropertyReader.Get(data, "Closed"))) throw new InvalidOperationException("InputAlreadyClosed");
                ReadEvent();
                if (Completed) throw new InvalidOperationException("InputProcessExited");
            }
            offset += count;
        }
    }

    /// <summary>Writes UTF-8 text to the native input.</summary>
    /// <param name="text">Text to encode and write.</param>
    public void WriteText(string text) => WriteBytes(Encoding.UTF8.GetBytes(text));

    /// <summary>Closes the native input.</summary>
    public void CompleteInput() { Control("eof", null); InputClosed = true; }

    /// <summary>Requests cancellation of the native process.</summary>
    public void Cancel() => Control("cancel", null);

    /// <summary>Stops the owned native process and supplies an exit status for outcome classification.</summary>
    /// <param name="exitCode">Requested status, independent of the observed native exit code.</param>
    public void Exit(int exitCode)
    {
        // A final decoded record can be dispatched while draining, after native completion.
        if (NativeStarted && Completed && Lifecycle == "Draining") return;
        Control("exit", new Hashtable { ["ExitCode"] = exitCode });
    }

    /// <summary>Resizes the pseudo terminal.</summary>
    /// <param name="columns">Column count.</param>
    /// <param name="rows">Row count.</param>
    public void Resize(int columns, int rows) => Control("resize", new Hashtable { ["Columns"] = columns, ["Rows"] = rows });

    /// <summary>Declares the replayed event ignored by the analysis.</summary>
    public void MarkIgnored()
    {
        if (CurrentRecallEvent is null) throw new InvalidOperationException("RecallCursorUnavailable");
        IgnoredSequences.Add(Convert.ToInt64(Unwrap(PropertyReader.Get(CurrentRecallEvent, "Sequence")), CultureInfo.InvariantCulture));
    }

    /// <summary>Sends a lifecycle control for the owned native child.</summary>
    /// <param name="action">eof, cancel, exit or resize.</param>
    /// <param name="options">Additional control fields.</param>
    private void Control(string action, IDictionary? options)
    {
        if (IsRecall) throw new InvalidOperationException("ProcessControlUnavailableDuringRecall");
        if (!NativeStarted || Completed) throw new InvalidOperationException("NativeSessionNotRunning");
        var header = new Hashtable { ["Action"] = action, ["InvocationId"] = InvocationId };
        if (options is not null) foreach (DictionaryEntry entry in options) header[entry.Key] = entry.Value;
        Send(header, []);
    }

    /// <summary>Performs one engine exchange.</summary>
    /// <param name="header">Control fields.</param>
    /// <param name="payload">Transient input block.</param>
    internal EngineReply Send(Hashtable header, byte[] payload) => (Exchange ?? throw new InvalidOperationException("EngineUnavailable"))(header, payload);

    /// <summary>Appends one diagnostic record.</summary>
    internal void AddError(string code, string phase, string message) => Errors.Add(new Hashtable { ["Code"] = code, ["Phase"] = phase, ["Message"] = message });

    /// <summary>Detects inline analysis independently of handler resolution.</summary>
    internal static bool HasAnalysisCallback(Hashtable request) =>
        request.ContainsKey("OnOutput") || request.ContainsKey("OnStdOut") || request.ContainsKey("OnStdErr") || request.ContainsKey("OnComplete");

    /// <summary>Pushes one Type/Data event to listeners and retains it only with -CollectEvents; never changes analysis completeness.</summary>
    /// <param name="kind">Caller-defined event type.</param>
    /// <param name="data">Caller-owned payload, preserved locally without enumeration or serialization.</param>
    public void Emit(string kind, object? data)
    {
        var value = new PSObject();
        value.TypeNames.Insert(0, "Quietly.Event");
        value.Properties.Add(new PSNoteProperty("Type", kind));
        value.Properties.Add(new PSNoteProperty("Data", Normalize(data)));
        if (CollectEvents) Events.Add(value);
        for (int i = 0; i < Listeners.Length; i++)
        {
            if (disabledListeners?.Contains(i) == true) continue;
            var watch = Stopwatch.StartNew();
            try { Callback(Listeners[i], [value!, this], true); }
            catch (Exception error) { (disabledListeners ??= []).Add(i); AddError("ListenerFailed", "Emit", $"Listener[{i}]: {error.Message}"); }
            finally { CallbackMs += watch.Elapsed.TotalMilliseconds; }
        }
    }

    /// <summary>Applies the same PSObject-unwrapping rule used for a callback's return value, so <see cref="Events"/> and listener payloads follow the same convention as -OnComplete.</summary>
    private static object? Normalize(object? evt) => evt is PSObject wrapped ? (wrapped.BaseObject is PSCustomObject ? wrapped : wrapped.BaseObject) : evt;

    /// <summary>Enforces zero/one callback emissions and preserves a single array as one business value.</summary>
    /// <param name="callback">Caller-owned script block, including its lexical scope.</param>
    /// <param name="arguments">Callback arguments.</param>
    /// <param name="noOutput">Requires zero emissions for streaming consumers.</param>
    internal static (bool HasValue, object? Value) Callback(object? callback, object[] arguments, bool noOutput)
    {
        if (Unwrap(callback) is not ScriptBlock block) throw new InvalidOperationException("CallbackMustBeScriptBlock");
        var values = block.Invoke(arguments);
        if (values.Count > 1 || (noOutput && values.Count > 0)) throw new InvalidOperationException("CallbackUnexpectedOutput");
        if (values.Count == 0) return (false, null);
        PSObject first = values[0];
        return (true, first?.BaseObject is PSCustomObject ? first : first?.BaseObject);
    }

    /// <summary>Removes a PowerShell wrapper from a plain value.</summary>
    internal static object? Unwrap(object? value) => value is PSObject wrapped ? wrapped.BaseObject : value;

    /// <summary>Reads the observers of -Listeners; an empty sequence means none.</summary>
    /// <param name="value">Raw -Listeners argument.</param>
    internal static ScriptBlock[] NormalizeListeners(object? value) => NormalizeBlocks(value, "ListenerMustBeScriptBlock");

    /// <summary>Reads the blocks of one event handler option, which needs at least one.</summary>
    /// <param name="value">Raw argument of -OnOutput, -OnStdOut, -OnStdErr or -OnComplete.</param>
    internal static ScriptBlock[] NormalizeHandlers(object? value)
    {
        const string code = "CallbackMustBeScriptBlock";
        ScriptBlock[] blocks = NormalizeBlocks(value, code);
        return blocks.Length > 0 ? blocks : throw new InvalidOperationException(code);
    }

    /// <summary>Accepts a single ScriptBlock or a sequence of ScriptBlock values; rejects anything else.</summary>
    /// <param name="value">Raw option value.</param>
    /// <param name="code">Stable code of the refusal.</param>
    private static ScriptBlock[] NormalizeBlocks(object? value, string code)
    {
        object? unwrapped = Unwrap(value);
        if (unwrapped is ScriptBlock single) return [single];
        if (unwrapped is IEnumerable sequence and not string)
            return sequence.Cast<object?>().Select(item => Unwrap(item) as ScriptBlock ?? throw new InvalidOperationException(code)).ToArray();
        throw new InvalidOperationException(code);
    }

    /// <summary>Equivalent of Test-Path -LiteralPath for files and directories.</summary>
    private static bool PathExists(string path) => File.Exists(path) || Directory.Exists(path);

    /// <summary>Reads IsCancellationRequested from a token or a token-like object.</summary>
    private static bool IsCancelled(object? token) => Unwrap(token) is CancellationToken real ? real.IsCancellationRequested : LanguagePrimitives.IsTrue(PropertyReader.Get(token, "IsCancellationRequested"));

    /// <summary>Checks the caller's explicit cancellation file or token.</summary>
    /// <param name="request">Validated facade options.</param>
    internal static bool CancellationRequested(Hashtable request) =>
        (request.ContainsKey("CancellationFile") && PathExists(Convert.ToString(Unwrap(request["CancellationFile"]), CultureInfo.InvariantCulture)!))
        || (request.ContainsKey("CancellationToken") && IsCancelled(request["CancellationToken"]));
}

/// <summary>Builds caller-local runtimes bound to the engine exchange; shared by the cmdlets that start invocations.</summary>
public abstract class RuntimeCmdlet : EngineCmdlet
{
    /// <summary>Creates one fresh runtime for a validated request.</summary>
    /// <param name="request">Explicit call options and native argument vector.</param>
    /// <param name="parent">Enclosing runtime, if the call is nested.</param>
    /// <param name="sessionId">Identity of the PowerShell session.</param>
    /// <param name="recall">Captured evidence for an offline replay, or null for a live invocation.</param>
    /// <param name="watchUi">Shared dashboard owned by the watcher.</param>
    /// <param name="watchCancellation">Cancellation check owned by the watcher.</param>
    /// <param name="watch">Trigger and disk changes of the Watch cycle.</param>
    internal QuietRuntime CreateRuntime(Hashtable request, QuietRuntime? parent, object? sessionId, RecallCapture? recall = null,
        QuietUiRenderer? watchUi = null, Func<bool>? watchCancellation = null, WatchBatch? watch = null)
    {
        string id = Guid.NewGuid().ToString("N");
        InvocationPolicy policy = InvocationPolicy.ForRequest(request);
        var runtime = new QuietRuntime
        {
            InvocationId = id, ParentId = parent?.InvocationId, RootId = parent?.RootId ?? id, SessionId = sessionId, Request = request,
            Context = request.ContainsKey("Context") ? request["Context"] : parent?.Context,
            State = request.ContainsKey("State") ? request["State"] : new Hashtable(),
            PrepareMeasurements = LanguagePrimitives.IsTrue(Setting("telemetry.enabled")),
            Mode = policy.Mode,
            // A replay request names no executable: only the capture knows the command line, when it saved one.
            ArgvString = recall is null ? NativeCommandLine.Display(request) : recall.ArgvString,
            IsRecall = recall is not null, Recall = recall, Ui = watchUi,
            // A Watch is refused inside a call: a cycle has no parent and a nested call has no check of its own.
            WatchCancellation = parent is null ? watchCancellation : parent.WatchCancellation,
            Watch = parent is null ? watch : parent.Watch,
        };
        if (request.ContainsKey("Data")) runtime.Data = request["Data"];
        runtime.CollectEvents = request.ContainsKey("CollectEvents") && LanguagePrimitives.IsTrue(request["CollectEvents"]);
        // A handler serves its caller: the calls it makes answer under the budget choice of that caller.
        runtime.NoBudget = DeliveryCmdlet.LiftsBudget(request) || parent is { Handler: not null, NoBudget: true };
        runtime.Listeners = request.ContainsKey("Listeners") ? QuietRuntime.NormalizeListeners(request["Listeners"]) : [];
        runtime.Exchange = BuildExchange();
        runtime.JoinRedaction(parent);
        // The log of a call a handler serves receives the handler's business calls, not its probes and observations.
        // A call nested in a callback is another call: it logs only where it names a file itself.
        if (request.ContainsKey("LogFile")) runtime.Log = runtime.OwnedLog = RecordLog.Open(InvariantText.Of(QuietRuntime.Unwrap(request["LogFile"])));
        else if (parent?.Handler is not null && InvariantText.Of(QuietRuntime.Unwrap(request["Role"])) == "Business") runtime.Log = parent.Log;
        string? name = request.ContainsKey("RecallName") ? Convert.ToString(QuietRuntime.Unwrap(request["RecallName"]), CultureInfo.InvariantCulture) : null;
        if (request.ContainsKey("SaveRecall") && LanguagePrimitives.IsTrue(request["SaveRecall"]))
        {
            // A missing root reads as null, which converts to the empty text that selects the configured root.
            string root = RecallCommandSupport.ResolveRoot(Convert.ToString(QuietRuntime.Unwrap(request["RecallRoot"]), CultureInfo.InvariantCulture)!, CurrentDirectory);
            // A redacted call writes its command line at its end, once every value is registered: no manifest ever holds it as the caller wrote it.
            try { runtime.RecallWriter = RecallStore.CreateAsync(root, name, RecallSettings(request), runtime.Redaction is null ? runtime.ArgvString : null, runtime.Redaction is not null).GetAwaiter().GetResult(); }
            // No call will run to close the log this one opened.
            catch (Exception) { runtime.OwnedLog?.Dispose(); throw; }
        }
        if (request.ContainsKey("RecallOptions"))
            runtime.RecallCollector = new RecallCollector((RecallOptions)LanguagePrimitives.ConvertTo(request["RecallOptions"], typeof(RecallOptions)), runtime.RecallWriter?.RecallId, name);
        if (watchCancellation is null && policy.UiMaxLines is { } maxLines)
        {
            IUiSurface surface;
            try { surface = AnsiConsole.Profile.Capabilities.Interactive ? new SpectreLiveSurface() : new AppendOnlySurface(); }
            catch (Exception error)
            {
                // A second -UI call concurrently Live in this same process (Spectre forbids nested Live/Status/Progress
                // sessions) falls back to the append-only surface rather than failing the whole invocation.
                runtime.AddError("UiRenderUnavailable", "Ui", error.Message);
                surface = new AppendOnlySurface();
            }
            // The heading below names the directory, which a redacted call may hide: its dashboard waits for the masks.
            runtime.Ui = new QuietUiRenderer(maxLines, surface, runtime.AddError, null, runtime.Redaction is not null);
            string directory = InvariantText.Of(QuietRuntime.Unwrap(request["WorkingDirectory"]));
            string tool = Path.GetFileName(InvariantText.Of(QuietRuntime.Unwrap(request["FilePath"])));
            runtime.Ui.SetHeader([$"Project: {Path.GetFileName(directory)} | Task: {tool}", directory]);
        }
        return runtime;
    }

    /// <summary>Projects only inert analysis settings, without native arguments or callbacks.</summary>
    /// <param name="request">Original request.</param>
    internal static RecallAnalysisSettings RecallSettings(Hashtable request) => new(
        StreamEncodings.Canonical(InvariantText.Of(QuietRuntime.Unwrap(request["StdOutEncoding"]))) ?? StreamEncodings.Utf8,
        StreamEncodings.Canonical(InvariantText.Of(QuietRuntime.Unwrap(request["StdErrEncoding"]))) ?? StreamEncodings.Utf8,
        RecordFraming.NameOf(request) is { } delimiter ? RecordFraming.Characters(delimiter) : null,
        Convert.ToInt32(QuietRuntime.Unwrap(request["MaxRecordBytes"]), CultureInfo.InvariantCulture),
        RecordFraming.ByteOf(request));

    /// <summary>Binds the exchange to the engine, honoring a session-level Send-QuietRequest function (test seam).</summary>
    private Func<Hashtable, byte[], EngineReply> BuildExchange()
    {
        if (FindFunction("Send-QuietRequest") is { } seam)
            return (header, payload) =>
            {
                var output = seam.ScriptBlock.Invoke(header, payload);
                PSObject reply = output.FirstOrDefault() ?? throw new InvalidOperationException("EmptyEngineReply");
                return new EngineReply(PropertyReader.Get(reply, "Header")!, LanguagePrimitives.ConvertTo<byte[]>(PropertyReader.Get(reply, "Payload") ?? Array.Empty<byte>()));
            };
        double timeout = IpcTimeout;
        string hosting = InvariantText.Of(QuietRuntime.Unwrap(Setting("engine.hosting")));
        string database = InvariantText.Of(QuietRuntime.Unwrap(Setting("telemetry.database")));
        return (header, payload) => EngineClient.Send(QuietSession.Engine ?? EngineLifecycle.Start(hosting, database, timeout), header, payload, timeout);
    }
}
