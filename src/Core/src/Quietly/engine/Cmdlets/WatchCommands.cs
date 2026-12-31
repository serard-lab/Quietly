using System.Collections;
using System.Diagnostics;
using System.Globalization;
using System.Management.Automation;
using Spectre.Console;

namespace Quietly.Cmdlets;

/// <summary>The console that Watch reads; tests replace it to drive the dashboard and the keypress trigger without a terminal.</summary>
internal static class WatchConsole
{
    /// <summary>True when standard input does not come from a console.</summary>
    internal static Func<bool> InputRedirected = () => Console.IsInputRedirected;
    /// <summary>True when standard output does not go to a console.</summary>
    internal static Func<bool> OutputRedirected = () => Console.IsOutputRedirected;
    /// <summary>True when a key waits in the console input buffer.</summary>
    internal static Func<bool> KeyAvailable = () => Console.KeyAvailable;
    /// <summary>Consumes one waiting key without echoing it.</summary>
    // Stryker disable once Boolean : echoing the consumed key is not observable without a real console
    internal static Action ReadKey = () => Console.ReadKey(intercept: true);
}

public sealed partial class InvokeQuietCallCommand
{
    /// <summary>Schedules the shared invocation closure and owns the optional Spectre session.</summary>
    /// <param name="request">Validated facade options.</param>
    /// <param name="maxLines">Number of lines per dashboard lane, or null for pipeline output.</param>
    /// <param name="execute">One completed invocation and its delivery, given the batch of its cycle. Returns false to stop watching.</param>
    private void RunWatch(Hashtable request, int? maxLines, Func<QuietUiRenderer?, Func<bool>?, WatchBatch?, bool> execute)
    {
        if (QuietCallState.Depth > 0 || QuietCallState.RecallDepth > 0)
            throw new InvalidOperationException("WatchRequiresTopLevelInvocation");
        bool onKeypress = LanguagePrimitives.IsTrue(request["KeyPress"]);
        if (onKeypress && WatchConsole.InputRedirected())
            throw new InvalidOperationException("KeyPressRequiresConsoleInput");

        bool Cancelled() => stopping || QuietRuntime.CancellationRequested(request);
        if (Cancelled()) return;

        TimeSpan? interval = request["Timer"] as TimeSpan?;
        QuietUiRenderer? ui = null;
        string? renderError = null;
        WatchChangeCollector? changes = null;
        WatchSource? source = null;
        try
        {
            if (request.ContainsKey("Watch"))
            {
                changes = new WatchChangeCollector(request["WatchSettle"] as TimeSpan? ?? TimeSpan.FromMilliseconds(100), TimeProvider.System);
                source = WatchSource.Start(ReadQuietArgumentsCommand.WatchPaths(request["Watch"], CurrentDirectory),
                    NativeCommandLine.Arguments(request["WatchSkip"]), NativeCommandLine.Arguments(request["WatchSkipFromFile"]),
                    NativeCommandLine.Arguments(request["WatchOnly"]), NativeCommandLine.Arguments(request["WatchOnlyFromFile"]),
                    OperatingSystem.IsWindows(), changes);
            }
            if (maxLines is { } lines && !WatchConsole.InputRedirected() && !WatchConsole.OutputRedirected())
            {
                try
                {
                    if (AnsiConsole.Profile.Capabilities.Interactive)
                    {
                        var triggers = new List<string>();
                        if (interval is { } delay) triggers.Add("every " + delay.TotalMilliseconds.ToString(CultureInfo.InvariantCulture) + " ms");
                        if (changes is not null) triggers.Add("on file changes");
                        if (onKeypress) triggers.Add("press any key");
                        ui = new QuietUiRenderer(lines, new SpectreLiveSurface(minimumHeaderLines: 4),
                            (_, _, message) => Interlocked.Exchange(ref renderError, message),
                            [$"Watch {NativeCommandLine.Display(request)} | {string.Join(" or ", triggers)} | Ctrl+C to stop"],
                            // The heading holds the command line: under a redaction it waits for the first cycle to register its values.
                            request.ContainsKey("Redact"));
                    }
                }
                catch (Exception error) when (error is not PipelineStoppedException)
                {
                    WriteWarning("Watch UI unavailable: " + error.Message);
                }
            }
            string? trigger = "Start";
            while (trigger is not null && !Cancelled())
            {
                if (ui is not null && Volatile.Read(ref renderError) is { } message)
                {
                    ui.Dispose();
                    ui = null;
                    WriteWarning("Watch UI stopped: " + message);
                }
                // A cycle takes every change collected so far, whatever starts it, so none of them starts one more.
                WatchBatch batch = changes?.Take(trigger) ?? new WatchBatch(trigger, [], false);
                if (request.ContainsKey("OnWatch") && (batch.Changes.Count > 0 || batch.Overflow)) NotifyOnWatch(request["OnWatch"], batch);
                if (!execute(ui, Cancelled, batch)) break;
                trigger = WaitForWatchTrigger(interval, onKeypress, changes, Cancelled);
            }
        }
        finally
        {
            source?.Dispose();
            ui?.Dispose();
        }
    }

    /// <summary>Tells the caller what changed on disk, on the pipeline thread, before the cycle those changes start.</summary>
    /// <param name="callback">The -OnWatch script block.</param>
    /// <param name="batch">Changes of the cycle.</param>
    /// <exception cref="InvalidOperationException">OnWatchFailed when the script block throws; CallbackUnexpectedOutput when it writes output.</exception>
    private static void NotifyOnWatch(object? callback, WatchBatch batch)
    {
        try { _ = QuietRuntime.Callback(callback, [batch], noOutput: true); }
        // The code is the innermost message, which callers read: the script error is quoted, not chained.
        catch (RuntimeException error) when (error is not PipelineStoppedException) { throw new InvalidOperationException("OnWatchFailed: " + error.Message); }
    }

    /// <summary>Waits after a completed cycle until the first enabled trigger or cancellation; the caller tests
    /// cancellation again before the next cycle. The next cycle starts at most one 25 ms poll after its trigger.</summary>
    /// <param name="interval">Optional delay before the next execution.</param>
    /// <param name="onKeypress">Whether to consume console keys while waiting.</param>
    /// <param name="changes">Collector of file-system changes, or null without -Watch.</param>
    /// <param name="cancelled">Tests for pipeline or caller cancellation.</param>
    /// <returns>KeyPress, FileSystem or Timer; null when cancelled.</returns>
    /// <exception cref="InvalidOperationException">WatchUnavailable when a system watcher failed.</exception>
    private static string? WaitForWatchTrigger(TimeSpan? interval, bool onKeypress, WatchChangeCollector? changes, Func<bool> cancelled)
    {
        var delay = Stopwatch.StartNew();
        while (!cancelled())
        {
            if (onKeypress && WatchConsole.KeyAvailable())
            {
                WatchConsole.ReadKey();
                return "KeyPress";
            }
            if (changes?.Failure is { } failure) throw new InvalidOperationException("WatchUnavailable: " + failure);
            if (changes?.Ready == true) return "FileSystem";
            // Stryker disable once Equality : the elapsed time never equals the interval to the tick, so the two bounds agree
            if (interval.HasValue && delay.Elapsed >= interval.Value) return "Timer";
            // Stryker disable once Statement : the pause only yields the processor between two checks
            Thread.Sleep(25);
        }
        return null;
    }

    /// <summary>Formats a bounded snapshot when a callback or handler supplied no dashboard lanes.</summary>
    /// <param name="result">Latest cycle result.</param>
    /// <param name="request">Caller delivery limits and projection.</param>
    private string[] WatchPreview(PSObject result, Hashtable request)
    {
        try
        {
            // A preview is never measured, so it needs no encoding.
            return Deliver(result, Convert.ToInt32(QuietRuntime.Unwrap(request["MaxItems"]), CultureInfo.InvariantCulture),
                Convert.ToInt32(QuietRuntime.Unwrap(request["MaxOutputBytes"]), CultureInfo.InvariantCulture), null,
                yaml: true, measureDelivery: false, noBudget: LiftsBudget(request)).TrimEnd().Split('\n');
        }
        catch (Exception error) when (error is not PipelineStoppedException)
        {
            return ["Watch preview unavailable: " + error.Message];
        }
    }
}
