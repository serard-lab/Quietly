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
    /// <param name="execute">One completed invocation and its delivery. Returns false to stop watching.</param>
    private void RunWatch(Hashtable request, int? maxLines, Func<QuietUiRenderer?, Func<bool>?, bool> execute)
    {
        if (QuietCallState.Depth > 0 || QuietCallState.RecallDepth > 0)
            throw new InvalidOperationException("WatchRequiresTopLevelInvocation");
        bool onKeypress = LanguagePrimitives.IsTrue(request["WatchOnKeypress"]);
        if (onKeypress && WatchConsole.InputRedirected())
            throw new InvalidOperationException("WatchOnKeypressRequiresConsoleInput");

        bool Cancelled() => stopping || QuietRuntime.CancellationRequested(request);
        if (Cancelled()) return;

        TimeSpan? interval = request["Watch"] as TimeSpan?;
        QuietUiRenderer? ui = null;
        string? renderError = null;
        try
        {
            if (maxLines is { } lines && !WatchConsole.InputRedirected() && !WatchConsole.OutputRedirected())
            {
                try
                {
                    if (AnsiConsole.Profile.Capabilities.Interactive)
                    {
                        string trigger = interval is { } delay
                            ? "every " + delay.TotalMilliseconds.ToString(CultureInfo.InvariantCulture) + " ms" : "press any key";
                        if (interval is not null && onKeypress) trigger += " or press any key";
                        ui = new QuietUiRenderer(lines, new SpectreLiveSurface(minimumHeaderLines: 4),
                            (_, _, message) => Interlocked.Exchange(ref renderError, message),
                            [$"Watch {NativeCommandLine.Display(request)} | {trigger} | Ctrl+C to stop"]);
                    }
                }
                catch (Exception error) when (error is not PipelineStoppedException)
                {
                    WriteWarning("Watch UI unavailable: " + error.Message);
                }
            }
            while (!Cancelled())
            {
                if (ui is not null && Volatile.Read(ref renderError) is { } message)
                {
                    ui.Dispose();
                    ui = null;
                    WriteWarning("Watch UI stopped: " + message);
                }
                if (!execute(ui, Cancelled)) break;
                WaitForWatchTrigger(interval, onKeypress, Cancelled);
            }
        }
        finally { ui?.Dispose(); }
    }

    /// <summary>Waits after a completed cycle until the first enabled trigger or cancellation; the caller tests
    /// cancellation again before the next cycle. The next cycle starts at most one 25 ms poll after its interval.</summary>
    /// <param name="interval">Optional delay before the next execution.</param>
    /// <param name="onKeypress">Whether to consume console keys while waiting.</param>
    /// <param name="cancelled">Tests for pipeline or caller cancellation.</param>
    private static void WaitForWatchTrigger(TimeSpan? interval, bool onKeypress, Func<bool> cancelled)
    {
        var delay = Stopwatch.StartNew();
        while (!cancelled())
        {
            if (onKeypress && WatchConsole.KeyAvailable())
            {
                WatchConsole.ReadKey();
                return;
            }
            // Stryker disable once Equality : the elapsed time never equals the interval to the tick, so the two bounds agree
            if (interval.HasValue && delay.Elapsed >= interval.Value) return;
            // Stryker disable once Statement : the pause only yields the processor between two checks
            Thread.Sleep(25);
        }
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
                yaml: true, measureDelivery: false).TrimEnd().Split('\n');
        }
        catch (Exception error) when (error is not PipelineStoppedException)
        {
            return ["Watch preview unavailable: " + error.Message];
        }
    }
}
