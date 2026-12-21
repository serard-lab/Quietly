using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Quietly.Cmdlets;

/// <summary>Watch cycles of the invocation cmdlet without a console: interval, idle poll, cancellation and refusals.</summary>
internal static class WatchCmdletCases
{
    /// <summary>Runs the Watch cases; telemetry must already be disabled for the shared configuration snapshot.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace exposing the invocation and handler cmdlets.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        string binary = Path.GetFileNameWithoutExtension(Environment.ProcessPath)!;
        string path = Environment.ProcessPath!;
        string directory = Path.Combine(Path.GetTempPath(), "quiet-watch-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        string stop = Path.Combine(directory, "stop");
        // The handler counts its cycles and asks for cancellation through the file on the third one; it also matches the bare runner binary.
        void Register() => DeliveryCmdletCases.Script(runspace, "param($stop) $global:watchCycles = 0; $global:watchStop = $stop; Register-QuietHandler 'probe-watch' @{Binary='" + binary
            + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) $global:watchCycles++; if ($global:watchCycles -ge 3) { [IO.File]::WriteAllText($global:watchStop, '') }; $global:watchCycles}}", stop);
        void Unregister() => DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-watch; $global:watchCycles = $null; $global:watchStop = $null");
        try
        {
            await run("Watch repeats a call at its interval until the cancellation file appears", () =>
            {
                Register();
                try
                {
                    List<PSObject> results = Watch(runspace, path, "@{Watch=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                    Require(string.Join(",", results.Select(result => DeliveryCmdletCases.Member(result, "Data"))) == "1,2,3", "Watch cycles: " + results.Count);
                    Require(QuietCallState.Depth == 0, "Watch leaked a call");
                    List<PSObject> none = Watch(runspace, path, "@{Watch=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                    Require(none.Count == 0, "Watch ran although cancellation was already requested");
                }
                finally { Unregister(); File.Delete(stop); }
                return Task.CompletedTask;
            });

            await run("Watch stops after an unsupported call and waits on the idle poll until its token is cancelled", () =>
            {
                List<PSObject> unsupported = Watch(runspace, path, "@{Watch=[timespan]::FromMilliseconds(1)}");
                Require(unsupported.Count == 1 && Equals(DeliveryCmdletCases.Member(unsupported[0], "Outcome"), "Unsupported"), "An unsupported call was watched again");
                Register();
                try
                {
                    using var source = new CancellationTokenSource();
                    source.CancelAfter(TimeSpan.FromMilliseconds(300));
                    List<PSObject> idle = Watch(runspace, path, "@{Watch=$null;CancellationToken=$args[2];HandlerId='probe-watch'}", source.Token);
                    Require(idle.Count == 1 && source.IsCancellationRequested, "An idle Watch did not wait for its token: " + idle.Count);
                    using var late = new CancellationTokenSource();
                    late.CancelAfter(TimeSpan.FromMilliseconds(300));
                    List<PSObject> interval = Watch(runspace, path, "@{Watch=[timespan]::FromSeconds(30);CancellationToken=$args[2];HandlerId='probe-watch'}", late.Token);
                    Require(interval.Count == 1, "A cancelled interval wait ran another cycle");
                }
                finally { Unregister(); }
                return Task.CompletedTask;
            });

            await run("Watch is refused inside a call, during a recall and for keypresses without console input", () =>
            {
                QuietCallState.RecallDepth++;
                try { DeliveryCmdletCases.Expect(runspace, "WatchRequiresTopLevelInvocation", "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;Watch=[timespan]::FromSeconds(1)}", path); }
                finally { QuietCallState.RecallDepth--; }
                if (Console.IsInputRedirected)
                    DeliveryCmdletCases.Expect(runspace, "WatchOnKeypressRequiresConsoleInput", "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;WatchOnKeypress=$true}", path);
                return Task.CompletedTask;
            });
        }
        finally
        {
            try { Directory.Delete(directory, true); } catch (IOException) { }
        }
    }

    /// <summary>Runs one Watch call, bounded to a minute unless it brings its own token; the options script reads extra arguments from $args[2].</summary>
    private static List<PSObject> Watch(Runspace runspace, string path, string options, params object[] extra)
    {
        using var bound = new CancellationTokenSource(TimeSpan.FromMinutes(1));
        return DeliveryCmdletCases.Script(runspace, "$o = " + options + "; $o.FilePath = $args[0]; $o.Environment = @{}; $o.AsObject = $true; if (-not $o.ContainsKey('CancellationToken')) { $o.CancellationToken = $args[1] }; Invoke-QuietCall $o",
            [path, bound.Token, .. extra]);
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
