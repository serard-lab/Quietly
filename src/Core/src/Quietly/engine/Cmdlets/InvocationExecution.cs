using System.Collections;
using System.Globalization;
using System.Management.Automation;

namespace Quietly.Cmdlets;

/// <summary>Runs one invocation from its runtime to its finalized result envelope.</summary>
public sealed partial class InvokeQuietCallCommand
{
    /// <summary>Runs one invocation through finalization and returns its local result.</summary>
    /// <param name="original">Validated facade options.</param>
    /// <param name="watchUi">Caller-owned dashboard shared by all Watch cycles.</param>
    /// <param name="watchCancellation">Stop check for the Watch cycle and its native children.</param>
    /// <param name="watchBatch">Trigger and disk changes of the Watch cycle, exposed as the runtime's Watch.</param>
    private PSObject RunInvocation(Hashtable original, QuietUiRenderer? watchUi = null, Func<bool>? watchCancellation = null, WatchBatch? watchBatch = null)
    {
        bool measurePhases = original.ContainsKey("MeasurePhases") && LanguagePrimitives.IsTrue(original["MeasurePhases"]);
        if (QuietCallState.RecallDepth > 0) throw new InvalidOperationException("NativeExecutionUnavailableDuringRecall");
        Hashtable request = ApplyFactories(original);
        // Keep the caller's value out of resolution and the request retained by the result.
        request.Remove("HandlerArguments");
        var allocation = new AllocationMeter();
        // A new root request may establish a fresh engine; no outstanding invocation is retried.
        if (QuietCallState.Depth == 0 && QuietSession.Engine is { Broken: true }) EngineLifecycle.Stop(IpcTimeout);
        QuietRuntime runtime = CreateRuntime(request, QuietCallState.Current, QuietSession.SessionId,
            watchUi: watchUi, watchCancellation: watchCancellation, watch: watchBatch);
        var watch = System.Diagnostics.Stopwatch.StartNew();
        string outcome = "Success";
        PSObject result;
        QuietCallState.Push(runtime);
        try
        {
            try
            {
                runtime.Transition("Running");
                // A redaction callback that fails on the command line stops the call before anything starts: its diagnostic makes the outcome.
                if (runtime.RedactCommand())
                {
                    runtime.RevealUi();
                    request["FilePath"] = ApplicationResolver.Resolve(Text(request["FilePath"]), CurrentDirectory);
                    if (QuietRuntime.HasAnalysisCallback(request))
                    {
                        runtime.HandlerArguments = original["HandlerArguments"];
                        runtime.RunNative();
                    }
                    else outcome = RunCompanion(runtime, original);
                }
            }
            catch (Exception error) when (error is not PipelineStoppedException)
            {
                outcome = "Failed";
                runtime.AnalysisComplete = false;
                runtime.Errors.Add(new Hashtable { ["Code"] = "InvocationFailed", ["Phase"] = runtime.Lifecycle, ["Message"] = error.Message });
                // An unconfirmed start is released in the finally below, which disposes the invocation and kills any process it started.
                if (!runtime.NativeStarted && runtime.StartState == "StartRequested")
                    runtime.Execution = Execution("Failed", false, Rejected(error) ? "NotStarted" : "Unknown", "Finalized", "NativeStartUnconfirmed");
                if (runtime.NativeStarted && !runtime.Completed)
                {
                    try
                    {
                        runtime.Send(new Hashtable { ["Action"] = "cancel", ["InvocationId"] = runtime.InvocationId }, []);
                        while (!runtime.Completed) runtime.ReadEvent();
                    }
                    catch (Exception) { runtime.Execution = Execution("Failed", false, "Unknown"); }
                }
            }
            finally { if (watchUi is null) runtime.Ui?.Dispose(); }
            // The native outcome decides; a failure caught above also cleared AnalysisComplete, so it stays a failure below even after a native success.
            if (runtime.Execution is not null) outcome = Text(PropertyReader.Get(runtime.Execution, "Outcome"));
            RecallCapture? diskRecall = null;
            // A capture of redacted output misses what a failed analysis withheld: it is then no complete source.
            bool captured = Flag(runtime.Execution, "SourceComplete") && runtime.CaptureComplete;
            if (runtime.RecallWriter is { } writer)
            {
                try
                {
                    diskRecall = writer.CompleteAsync(captured, StatusOf(runtime.Execution), redactions: runtime.Redactions, argvString: runtime.ArgvString).GetAwaiter().GetResult();
                    if (request.ContainsKey("Zip") && LanguagePrimitives.IsTrue(request["Zip"]))
                    {
                        int level = request.ContainsKey("Compress") ? Convert.ToInt32(QuietRuntime.Unwrap(request["Compress"]), CultureInfo.InvariantCulture) : 6;
                        RecallArchive.ExportAsync(diskRecall, diskRecall.StoragePath + ".zip", true, level).GetAwaiter().GetResult();
                    }
                }
                catch (Exception error) when (error is not PipelineStoppedException)
                {
                    runtime.RecallSaveFailed = true;
                    diskRecall ??= writer.FailedSnapshot();
                    runtime.Errors.Add(new Hashtable { ["Code"] = "RecallSaveFailed", ["Phase"] = "SaveRecall", ["Message"] = error.Message });
                }
            }
            runtime.MaskErrors();
            if (runtime.RecallSaveFailed && outcome == "Success") outcome = "Failed";
            if (runtime.LogFailed && outcome == "Success") outcome = "Failed";
            if (!runtime.AnalysisComplete && outcome == "Success") outcome = "Failed";
            var issues = runtime.Children.Where(child => !string.Equals(Text(Members.Get(child, "Outcome")), "Success", StringComparison.OrdinalIgnoreCase)).ToList();
            if (issues.Count > 0 && outcome == "Success") outcome = Text(Members.Get(issues[0], "Outcome"));
            foreach (object child in runtime.Children)
                if (Members.Get(Members.Get(child, "Internal"), "Sources") is IDictionary sources)
                    foreach (object key in sources.Keys) runtime.Sources[key] = sources[key];
            long constructionStarted = System.Diagnostics.Stopwatch.GetTimestamp();
            bool sourceComplete = (runtime.Execution is null || Flag(runtime.Execution, "SourceComplete")) && runtime.Children.All(child => LanguagePrimitives.IsTrue(Members.Get(Members.Get(child, "Completeness"), "Source")));
            bool analysisComplete = runtime.AnalysisComplete && runtime.Children.All(child => LanguagePrimitives.IsTrue(Members.Get(Members.Get(child, "Completeness"), "Analysis")));
            if (runtime.Lifecycle == "Running") runtime.Transition("Draining");
            if (runtime.Lifecycle == "Draining") runtime.Transition("Completing");
            runtime.Transition("Finalized");
            // Every native execution, from the engine snapshot or the local Execution helper, carries EffectStatus.
            string effect = runtime.Execution is not null ? Text(PropertyReader.Get(runtime.Execution, "EffectStatus"))
                : runtime.Children.Any(child => Text(Members.Get(Members.Get(child, "Execution"), "EffectStatus")) == "Unknown") ? "Unknown" : "Observed";
            object? execution = CallerMetadata.Freeze(new Hashtable
            {
                ["State"] = runtime.Lifecycle, ["Native"] = runtime.Execution, ["ElapsedMs"] = watch.Elapsed.TotalMilliseconds, ["CallbackMs"] = runtime.CallbackMs,
                ["Children"] = runtime.Children.Count, ["EffectStatus"] = effect,
                ["Issues"] = issues.Select(issue => new Hashtable
                {
                    ["InvocationId"] = Members.Get(issue, "InvocationId"), ["Outcome"] = Members.Get(issue, "Outcome"),
                    ["EffectStatus"] = Members.Get(Members.Get(issue, "Execution"), "EffectStatus"), ["Error"] = Members.Get(issue, "Error"),
                }).ToArray(),
            }, MetadataAdapter.Instance);
            object? completeness = CallerMetadata.Freeze(new Hashtable { ["Source"] = sourceComplete, ["Analysis"] = analysisComplete }, MetadataAdapter.Instance);
            Hashtable? handlerUsed = runtime.Handler as Hashtable;
            var measurement = new PSObject();
            foreach ((string name, object? value) in new (string, object?)[] { ("Status", "CountersOnly"), ("OutputBytes", null), ("OutputTokens", null), ("NativeTokens", null), ("ReductionBytes", null), ("StorageError", null), ("Allocation", null), ("CompleteAllocation", runtime.CompleteAllocation) })
                measurement.Properties.Add(new PSNoteProperty(name, value));
            var truncation = new PSObject();
            truncation.Properties.Add(new PSNoteProperty("Applied", false));
            truncation.Properties.Add(new PSNoteProperty("Reasons", Array.Empty<object>()));
            result = new PSObject();
            foreach ((string name, object? value) in new (string, object?)[]
            {
                ("SchemaVersion", 1), ("Summary", handlerUsed is not null ? handlerUsed["Summary"] : "Native command processed."), ("Outcome", outcome), ("Data", runtime.Data),
                ("ExitCode", PropertyReader.Get(runtime.Execution, "ExitCode")), ("RequestedExitCode", PropertyReader.Get(runtime.Execution, "RequestedExitCode")),
                ("InvocationId", runtime.InvocationId), ("ParentId", runtime.ParentId), ("RootId", runtime.RootId), ("SessionId", runtime.SessionId), ("Context", runtime.Context),
                ("Error", runtime.Errors.ToArray()), ("Truncation", truncation), ("Measurement", measurement), ("Deliveries", new List<object>()),
                ("Internal", new Hashtable(StringComparer.OrdinalIgnoreCase) { ["Sources"] = runtime.Sources, ["Request"] = request, ["Handler"] = runtime.Handler, ["Administrative"] = false }),
            })
                result.Properties.Add(new PSNoteProperty(name, value));
            if (runtime.CollectEvents) result.Properties.Add(new PSNoteProperty("Events", runtime.Events.ToArray()));
            ResultMethods.Attach(result);
            FinalProperties.Set(result, "Execution", execution);
            FinalProperties.Set(result, "Completeness", completeness);
            if (request.ContainsKey("Redact")) FinalProperties.Set(result, "Redaction", runtime.RedactionReport());
            if (diskRecall is not null)
            {
                if (runtime.RecallCollector is { } collector) diskRecall.AttachMemorySnapshot(collector.Snapshot(captured, RecallSettings(request), diskRecall.SourceStatus, runtime.ArgvString, runtime.Redaction is not null, runtime.Redactions));
                FinalProperties.Set(result, "Recall", diskRecall);
            }
            else if (runtime.RecallCollector is { } memory)
                FinalProperties.Set(result, "Recall", memory.Snapshot(captured, RecallSettings(request), StatusOf(runtime.Execution), runtime.ArgvString, runtime.Redaction is not null, runtime.Redactions));
            Members.SetNote(measurement, "Allocation", allocation.Stop());
            Hashtable? phases = null;
            if (measurePhases)
            {
                phases = new Hashtable(StringComparer.Ordinal) {
                    ["ResultConstructionMs"] = System.Diagnostics.Stopwatch.GetElapsedTime(constructionStarted).TotalMilliseconds,
                    ["MetadataProjectionMs"] = null, ["SaveRoundTripMs"] = null, ["Storage"] = null,
                };
                Members.SetNote(measurement, "Phases", phases);
            }
            SaveInvocationMetadata(result, measurement, phases);
        }
        finally
        {
            if (runtime.RecallWriter is { } disposable) disposable.DisposeAsync().AsTask().GetAwaiter().GetResult();
            // Only the call that named the file closes it: a handler's business call writes to its caller's log.
            if (request.ContainsKey("LogFile")) runtime.Log?.Dispose();
            runtime.LeaveRedaction();
            QuietCallState.Pop();
            if (runtime.StartState != "NotStarted")
            {
                try { runtime.Send(new Hashtable { ["Action"] = "release", ["InvocationId"] = runtime.InvocationId }, []); } catch (Exception) { }
            }
        }
        QuietCallState.Current?.Children.Add(result);
        return result;
    }
}
