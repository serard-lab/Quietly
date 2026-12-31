using System.Collections;
using System.Globalization;
using System.Management.Automation;
using System.Runtime.CompilerServices;

namespace Quietly.Cmdlets;

/// <summary>Process-wide call stack and offline-analysis depth shared by live invocations and recall replays.</summary>
public static class QuietCallState
{
    /// <summary>Invocations currently in progress, innermost on top.</summary>
    private static readonly Stack<QuietRuntime> Calls = new();

    /// <summary>Greater than zero while a recall replay runs; native execution is refused meanwhile.</summary>
    public static int RecallDepth;

    /// <summary>Innermost invocation in progress, or null at the root.</summary>
    public static QuietRuntime? Current => Calls.Count > 0 ? Calls.Peek() : null;

    /// <summary>Number of invocations in progress.</summary>
    public static int Depth => Calls.Count;

    /// <summary>Registers an invocation as the innermost one.</summary>
    /// <param name="runtime">Invocation being started.</param>
    internal static void Push(QuietRuntime runtime) => Calls.Push(runtime);

    /// <summary>Removes the innermost invocation.</summary>
    internal static void Pop() => Calls.Pop();
}

/// <summary>Getter-only result properties that do not retain the invocation runtime.</summary>
public static class FinalProperties
{
    /// <summary>Values stored per result object.</summary>
    private static readonly ConditionalWeakTable<PSObject, Dictionary<string, object?>> Values = new();

    /// <summary>Installs a read-only metadata property on a result, replacing any earlier member of that name.</summary>
    /// <param name="target">Local result envelope.</param>
    /// <param name="name">Execution, Completeness, Recall or Redaction.</param>
    /// <param name="value">Detached snapshot, never business Data.</param>
    internal static void Set(PSObject target, string name, object? value)
    {
        Values.GetOrCreateValue(target)[name] = value;
        // Properties.Add replaces an instance member of the same name.
        string method = "Get" + name;
        target.Properties.Add(new PSCodeProperty(name, typeof(FinalProperties).GetMethod(method)!));
    }

    private static object? Read(PSObject target, string name) => Values.TryGetValue(target, out var map) && map.TryGetValue(name, out var value) ? value : null;

    /// <summary>Getter of the Execution snapshot.</summary>
    /// <param name="target">Result.</param>
    public static object? GetExecution(PSObject target) => Read(target, "Execution");

    /// <summary>Getter of the Completeness snapshot.</summary>
    /// <param name="target">Result.</param>
    public static object? GetCompleteness(PSObject target) => Read(target, "Completeness");

    /// <summary>Getter of the Recall capture.</summary>
    /// <param name="target">Result.</param>
    public static object? GetRecall(PSObject target) => Read(target, "Recall");

    /// <summary>Getter of the Redaction report.</summary>
    /// <param name="target">Result.</param>
    public static object? GetRedaction(PSObject target) => Read(target, "Redaction");
}

/// <summary>Resolves an executable the way command discovery does for applications, without scanning modules.</summary>
internal static class ApplicationResolver
{
    /// <summary>Finds the full path of an executable.</summary>
    /// <param name="name">Bare command name or path.</param>
    /// <param name="directory">Directory that anchors relative paths.</param>
    internal static string Resolve(string name, string directory)
    {
        if (name.Length > 0)
        {
            bool hasDirectory = name.Contains('/') || name.Contains(Path.DirectorySeparatorChar) || Path.IsPathRooted(name);
            IEnumerable<string> roots = hasDirectory ? [Path.GetDirectoryName(Path.GetFullPath(name, directory)) ?? directory] : Environment.GetEnvironmentVariable("PATH")?.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries) ?? [];
            // A bare name is its own file name.
            string leaf = Path.GetFileName(name);
            foreach (string root in roots)
            {
                foreach (string candidate in Candidates(root, leaf))
                    if (File.Exists(candidate) && IsExecutable(candidate)) return Path.GetFullPath(candidate);
            }
        }
        throw new CommandNotFoundException($"The term '{name}' is not recognized as a name of a cmdlet, function, script file, or executable program.");
    }

    private static IEnumerable<string> Candidates(string root, string leaf)
    {
        // Stryker disable once all : Unix only; the mutation campaign runs on Windows, and the Linux coverage run executes this line.
        if (!OperatingSystem.IsWindows()) { yield return Path.Combine(root, leaf); yield break; }
        string[] extensions = (Environment.GetEnvironmentVariable("PATHEXT") ?? ".COM;.EXE;.BAT;.CMD").Split(';', StringSplitOptions.RemoveEmptyEntries);
        // An empty extension never matches, since the list drops empty entries.
        if (extensions.Contains(Path.GetExtension(leaf), StringComparer.OrdinalIgnoreCase)) yield return Path.Combine(root, leaf);
        foreach (string suffix in extensions) yield return Path.Combine(root, leaf + suffix);
    }

    // Stryker disable once all : the mode test runs on Unix only; the mutation campaign runs on Windows, and the Linux coverage run executes it.
    private static bool IsExecutable(string path) =>
        OperatingSystem.IsWindows() || (File.GetUnixFileMode(path) & (UnixFileMode.UserExecute | UnixFileMode.GroupExecute | UnixFileMode.OtherExecute)) != 0;
}

/// <summary>Owns one caller-local invocation lifecycle: native execution or handler, result envelope, telemetry and delivery.</summary>
[Cmdlet(VerbsLifecycle.Invoke, "QuietCall")]
public sealed partial class InvokeQuietCallCommand : DeliveryCmdlet
{
    private volatile bool stopping;

    /// <summary>Validated facade options.</summary>
    [Parameter(Position = 0, Mandatory = true)]
    public Hashtable Request { get; set; } = new();

    /// <inheritdoc />
    protected override void EndProcessing()
    {
        try
        {
            if (Request.ContainsKey("RecallId"))
            {
                WriteObject(RunSavedRecall(Request));
                return;
            }
            InvocationPolicy policy = InvocationPolicy.ForRequest(Request);
            bool watching = InvocationPolicy.IsWatch(Request);

            bool Execute(QuietUiRenderer? ui, Func<bool>? cancelled, WatchBatch? watch)
            {
                PSObject result = RunInvocation(Request, ui, cancelled, watch);
                var call = (Hashtable)Members.Get(Members.Get(result, "Internal"), "Request")!;
                string outcome = Text(Members.Get(result, "Outcome"));
                // A stopped pipeline takes no output; the Watch loop sees the stop through its own cancellation check.
                if (!stopping)
                {
                    if (ui is null)
                        WriteObject(DeliverInvocation(result, call, policy.Delivery, yamlDocumentStart: watching));
                    else
                        ui.PublishWatchFrame($"{DateTime.Now:HH:mm:ss} | {outcome}", () => WatchPreview(result, call));
                }
                return outcome != "Unsupported";
            }

            if (watching) RunWatch(Request, policy.UiMaxLines, Execute);
            else Execute(null, null, null);
        }
        catch (Exception error) when (error is not PipelineStoppedException) { FailWith(error); }
    }

    /// <inheritdoc />
    protected override void StopProcessing() => stopping = true;

    /// <summary>Evaluates zero-argument factories on a copy so each real call gets fresh business values.</summary>
    internal static Hashtable ApplyFactories(Hashtable request)
    {
        var copy = (Hashtable)request.Clone();
        foreach (string name in new[] { "Data", "State" })
        {
            string factory = name + "Factory";
            if (!copy.ContainsKey(factory)) continue;
            if (QuietRuntime.Unwrap(copy[factory]) is not ScriptBlock block) throw new InvalidOperationException("CallbackMustBeScriptBlock");
            var values = block.Invoke();
            if (values.Count != 1) throw new InvalidOperationException("QuietFactoryMustReturnOneValue: " + factory);
            PSObject first = values[0];
            if (name == "State" && first?.BaseObject is not Hashtable) throw new InvalidOperationException("QuietStateFactoryMustReturnHashtable");
            copy[name] = first?.BaseObject is PSCustomObject ? first : first?.BaseObject;
            copy.Remove(factory);
        }
        return copy;
    }

    private static string Text(object? value) => InvariantText.Of(QuietRuntime.Unwrap(value));

    private static bool Flag(object? execution, string name) => execution is not null && LanguagePrimitives.IsTrue(PropertyReader.Get(execution, name));

    private static RecallSourceStatus? StatusOf(object? execution) => execution is null ? null : new RecallSourceStatus(
        Text(PropertyReader.Get(execution, "Outcome")),
        PropertyReader.Get(execution, "ExitCode") is { } code ? Convert.ToInt32(QuietRuntime.Unwrap(code), CultureInfo.InvariantCulture) : null,
        Text(PropertyReader.Get(execution, "EffectStatus")));

    private static PSObject Execution(string outcome, bool? complete, string effect, string? state = null, string? error = null)
    {
        var value = new PSObject();
        value.Properties.Add(new PSNoteProperty("Outcome", outcome));
        value.Properties.Add(new PSNoteProperty("ExitCode", null));
        value.Properties.Add(new PSNoteProperty("SourceComplete", complete));
        value.Properties.Add(new PSNoteProperty("EffectStatus", effect));
        if (state is not null) value.Properties.Add(new PSNoteProperty("State", state));
        if (error is not null) value.Properties.Add(new PSNoteProperty("Error", error));
        return value;
    }

    private static bool Rejected(Exception error)
    {
        for (Exception? current = error; current is not null; current = current.InnerException)
            if (current.Data.Contains("QuietlyRequestRejected")) return true;
        return false;
    }

    /// <summary>Reports the storage failure behind a PowerShell wrapper, or the failure itself.</summary>
    /// <param name="error">Failure raised while saving telemetry.</param>
    internal static string StorageMessage(Exception error) => error is RuntimeException { InnerException: { } inner } ? inner.Message : error.Message;

    /// <summary>Resolves and runs a handler with access to Core for version probes and complementary commands.</summary>
    /// <param name="runtime">Active parent invocation.</param>
    /// <param name="original">Caller options before extracting handler arguments.</param>
    private string RunCompanion(QuietRuntime runtime, Hashtable original)
    {
        runtime.CompanionCommandRunner = command => RunCompanionCommand(command, runtime);
        try
        {
            Hashtable? handler = HandlerRegistry.Resolve(runtime);
            if (handler is not null)
            {
                runtime.Handler = handler;
                runtime.HandlerArguments = original["HandlerArguments"];
                (bool has, object? value) = RunHandler(handler, runtime);
                if (has) runtime.Data = value;
            }
            // Recording or logging is a use of the output: either one runs a call that no callback and no handler would read.
            else if (!original.ContainsKey("HandlerArguments") && (LanguagePrimitives.IsTrue(runtime.Request["SaveRecall"]) || runtime.Request.ContainsKey("LogFile"))) RunDirect(runtime);
            else
            {
                runtime.Errors.Add(new Hashtable { ["Code"] = "HandlerNotFound", ["Phase"] = "Resolve", ["Message"] = "No compatible handler is registered. Supply -OnOutput, -OnStdOut, -OnStdErr or -OnComplete for direct execution." });
                return "Unsupported";
            }
            return "Success";
        }
        // Stryker disable once Block,Statement : once the call returns its runtime is no longer current, which InvokeCompanionCommand refuses already; clearing only frees the closure sooner.
        finally { runtime.CompanionCommandRunner = null; }
    }

    /// <summary>Runs the tool of a call that reads its output itself, through the output handlers registered for its binary.</summary>
    /// <param name="runtime">Active call with a resolved executable.</param>
    private void RunDirect(QuietRuntime runtime)
    {
        // Selecting can probe a version: the probe runs through Core as a call of this one, as a handler's does.
        Func<Hashtable, object>? bound = runtime.CompanionCommandRunner;
        runtime.CompanionCommandRunner = command => RunCompanionCommand(command, runtime);
        try { runtime.OutputStages = OutputHandlerRegistry.Select(runtime); }
        finally { runtime.CompanionCommandRunner = bound; }
        runtime.RunNative();
    }

    /// <summary>Executes a companion's prepared call through Core and finalizes its business result.</summary>
    /// <param name="handler">Selected handler, with a factory or legacy execution callback.</param>
    /// <param name="runtime">Parent call and caller-owned state.</param>
    private (bool HasValue, object? Value) RunHandler(Hashtable handler, QuietRuntime runtime)
    {
        if (handler.ContainsKey("CallbackFactory"))
        {
            (bool hasPlan, object? prepared) = QuietRuntime.Callback(handler["CallbackFactory"], [runtime], false);
            if (hasPlan && prepared is not null)
            {
                if (prepared is not Hashtable plan) throw new InvalidOperationException("QuietHandlerPlanMustBeHashtable");
                if (plan.ContainsKey("Data") && !plan.ContainsKey("Arguments")) return (true, plan["Data"]);
                return RunHandlerPlan(plan, runtime);
            }
        }
        if (!handler.ContainsKey("Execute")) throw new InvalidOperationException("QuietHandlerPlanRequired");
        return QuietRuntime.Callback(handler["Execute"], [runtime], false);
    }

    /// <summary>Runs and finalizes a factory's main request.</summary>
    /// <param name="plan">Arguments, native callback options, and optional result and cleanup callbacks.</param>
    /// <param name="runtime">Parent invocation whose resolved executable is inherited.</param>
    private (bool HasValue, object? Value) RunHandlerPlan(Hashtable plan, QuietRuntime runtime)
    {
        try
        {
            foreach (string field in new[] { "Finish", "Cleanup" })
                if (plan.ContainsKey(field) && QuietRuntime.Unwrap(plan[field]) is not ScriptBlock)
                    throw new InvalidOperationException("CallbackMustBeScriptBlock: " + field);
            object result = RunCompanionCommand(plan, runtime, runtime.HandlerArguments);
            return plan.ContainsKey("Finish") ? QuietRuntime.Callback(plan["Finish"], [result], false) : (true, Members.Get(result, "Data"));
        }
        finally
        {
            if (QuietRuntime.Unwrap(plan["Cleanup"]) is ScriptBlock cleanup) _ = QuietRuntime.Callback(cleanup, [], true);
        }
    }

    /// <summary>Executes a validated native request with its own result and source metadata.</summary>
    /// <param name="command">Exact native arguments and caller-local callback options.</param>
    /// <param name="runtime">Active parent that supplies the resolved executable and default working directory and environment.</param>
    /// <param name="handlerArguments">Caller value for the main plan only. Probes and auxiliary calls receive null.</param>
    private object RunCompanionCommand(Hashtable command, QuietRuntime runtime, object? handlerArguments = null)
    {
        if (!command.ContainsKey("Arguments") || QuietRuntime.Unwrap(command["Options"]) is not IDictionary options)
            throw new InvalidOperationException("QuietHandlerPlanRequiresArgumentsAndOptions");
        var tokens = new List<object?> { "-AsObject", "-Environment", runtime.Request["Environment"] };
        foreach (DictionaryEntry option in options)
        {
            if (option.Key is not string name || !HandlerPlanOptions.Contains(name))
                throw new InvalidOperationException("InvalidQuietHandlerPlanOption: " + Text(option.Key));
            tokens.Add("-" + name);
            tokens.Add(option.Value);
        }
        tokens.AddRange(["-FilePath", runtime.Request["FilePath"], "-ArgumentList", command["Arguments"]]);
        Hashtable child = ReadQuietArgumentsCommand.Parse(tokens.ToArray(), CurrentDirectory, Text(runtime.Request["WorkingDirectory"]));
        if (!QuietRuntime.HasAnalysisCallback(child)) throw new InvalidOperationException("QuietHandlerPlanRequiresCallbacks");
        if (handlerArguments is not null) child["HandlerArguments"] = handlerArguments;
        return RunInvocation(child);
    }

    /// <summary>Options a companion can set for the prepared native child, without changing caller delivery.</summary>
    private static readonly HashSet<string> HandlerPlanOptions = new(StringComparer.OrdinalIgnoreCase)
    {
        "WorkingDirectory", "Environment", "Role", "Data", "State", "OnOutput", "OnStdOut", "OnStdErr", "OnComplete",
        "TimeoutSeconds", "DrainTimeoutSeconds", "ReadBlockBytes", "MaxRecordBytes", "Transport", "TerminalSize",
        "InputText", "InputBytes", "InputPath", "Interaction", "CancellationFile", "CancellationToken",
        "SuccessExitCodes", "Encoding", "StdOutEncoding", "StdErrEncoding", "RecordDelimiter", "RecordByte", "Redact",
    };

    /// <summary>Routes quiet -RecallId before native resolution, probing or lifecycle orchestration; replays offline and delivers.</summary>
    /// <param name="request">Validated replay-only facade options.</param>
    private object RunSavedRecall(Hashtable request)
    {
        var replay = request["ReplayOptions"] as Hashtable ?? new Hashtable(StringComparer.OrdinalIgnoreCase);
        // A missing root reads as empty text, which selects the configured root.
        string root = Text(request["RecallRoot"]);
        RecallCapture capture = RecallStore.OpenAsync(RecallCommandSupport.ResolveRoot(root, CurrentDirectory), Text(request["RecallId"])).GetAwaiter().GetResult();
        PSObject result = RecallReplayer.Replay(this, capture, null, RecallReplayOptions.Parse(replay));
        return DeliverInvocation(result, request, InvocationPolicy.ExplicitDelivery(request) ?? InvocationDelivery.Json);
    }

    /// <summary>Returns the local result or applies the selected bounded serializer.</summary>
    /// <param name="result">Finalized result of one invocation.</param>
    /// <param name="request">Caller delivery options.</param>
    /// <param name="delivery">Selected output format.</param>
    /// <param name="yamlDocumentStart">Includes the YAML stream separator in the delivered representation.</param>
    private object DeliverInvocation(PSObject result, Hashtable request, InvocationDelivery delivery, bool yamlDocumentStart = false)
    {
        if (delivery == InvocationDelivery.Object) return result;
        return Deliver(result, Convert.ToInt32(QuietRuntime.Unwrap(request["MaxItems"]), CultureInfo.InvariantCulture), Convert.ToInt32(QuietRuntime.Unwrap(request["MaxOutputBytes"]), CultureInfo.InvariantCulture),
            Text(request["Tokenizer"]), delivery == InvocationDelivery.Yaml, yamlDocumentStart, noBudget: LiftsBudget(request));
    }

    /// <summary>Saves counters without serializing or enumerating Result.Data.</summary>
    private void SaveInvocationMetadata(PSObject result, PSObject measurement, Hashtable? phases = null)
    {
        if (!LanguagePrimitives.IsTrue(Setting("telemetry.enabled"))) return;
        try
        {
            long started = System.Diagnostics.Stopwatch.GetTimestamp();
            IDictionary metadata = ResultMetadata.Get(result);
            if (phases is not null) phases["MetadataProjectionMs"] = System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds;
            var header = new Hashtable { ["Action"] = "save", ["Kind"] = "invocation", ["Metadata"] = metadata };
            if (phases is not null) { header["MeasurePhases"] = true; started = System.Diagnostics.Stopwatch.GetTimestamp(); }
            object? storage = SaveMetadata(header);
            if (phases is not null) { phases["SaveRoundTripMs"] = System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds; phases["Storage"] = storage; }
        }
        catch (Exception error) when (error is not PipelineStoppedException)
        {
            Members.SetNote(measurement, "StorageError", StorageMessage(error));
            Members.SetNote(measurement, "Status", "StorageUnavailable");
        }
    }
}
