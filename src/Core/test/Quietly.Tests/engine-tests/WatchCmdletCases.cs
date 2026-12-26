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
                    File.Delete(stop);
                    DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                    using var yamlBound = new CancellationTokenSource(TimeSpan.FromMinutes(1));
                    List<PSObject> documents = DeliveryCmdletCases.Script(runspace, "Invoke-QuietCall @{Watch=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch';FilePath=$args[0];Environment=@{};"
                        + "AsYaml=$true;MaxItems=5;MaxOutputBytes=4096;Tokenizer='off';CancellationToken=$args[1]}", path, yamlBound.Token, stop);
                    Require(documents.Count == 3 && documents.All(item => item.BaseObject is string text && text.StartsWith("---\n", StringComparison.Ordinal)), "Watched YAML results did not start documents: " + documents.Count);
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

            await run("Watch draws its dashboard on an interactive console, follows keypresses and falls back when the dashboard fails", () =>
            {
                var saved = (WatchConsole.InputRedirected, WatchConsole.OutputRedirected, WatchConsole.KeyAvailable, WatchConsole.ReadKey);
                var console = Spectre.Console.AnsiConsole.Console;
                string fail = Path.Combine(directory, "fail");
                var output = new FailingWriter(fail);
                int keys = 0;
                try
                {
                    WatchConsole.InputRedirected = () => false;
                    WatchConsole.OutputRedirected = () => false;
                    WatchConsole.KeyAvailable = () => true;
                    WatchConsole.ReadKey = () => keys++;
                    Register();
                    try
                    {
                        // Checked first, on a plain console: a cycle that owned a second dashboard would deadlock the live ones below.
                        Spectre.Console.AnsiConsole.Console = SpectreConsole(output, interactive: false);
                        Dashboard(runspace, path, "@{UI=$true;HandlerId='probe-watch'}");
                        Require(output.Text.Contains("| Task: ", StringComparison.Ordinal), "An unwatched UI call drew no dashboard of its own: " + output.Text);
                        output.Clear();
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        Spectre.Console.AnsiConsole.Console = SpectreConsole(output, interactive: true);
                        List<PSObject> drawn = Dashboard(runspace, path, "@{UI=$true;Watch=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                        Require(drawn.Count == 0, "A dashboard Watch also wrote its results: " + drawn.Count);
                        Require(output.Text.Contains("| every 30 ms | Ctrl+C to stop") && output.Text.Contains("| Success"), "The dashboard heading or status was not drawn: " + output.Text);
                        File.Delete(stop);
                        output.Clear();
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        Dashboard(runspace, path, "@{UI=$true;Watch=[timespan]::FromSeconds(30);WatchOnKeypress=$true;CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                        Require(output.Text.Contains("| every 30000 ms or press any key |") && keys == 2, "A keypress did not trigger the next cycle: " + keys);
                        File.Delete(stop);
                        output.Clear();
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        Dashboard(runspace, path, "@{UI=$true;WatchOnKeypress=$true;MaxItems='many';CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                        Require(output.Text.Contains("| press any key |") && output.Text.Contains("Watch preview unavailable:"), "A failing preview was not shown: " + output.Text);
                        File.Delete(stop);
                        output.Clear();
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        // The preview is YAML within the caller's item budget and is never measured, even with telemetry on.
                        System.Collections.IDictionary values = Quietly.ConfigurationService.Snapshot(Directory.GetCurrentDirectory()).Values;
                        object? telemetry = values["telemetry.enabled"];
                        values["telemetry.enabled"] = true;
                        try
                        {
                            DeliveryCmdletCases.Script(runspace, "$global:previewSaves = 0; function global:Send-QuietRequest { param($h) if ($h.Kind -eq 'delivery') { $global:previewSaves++ } }");
                            Dashboard(runspace, path, "@{UI=$true;WatchOnKeypress=$true;MaxItems=5;MaxOutputBytes=4096;Projection={param($d) 1..8};CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                            int saves = Convert.ToInt32(DeliveryCmdletCases.Script(runspace, "$global:previewSaves").Single().BaseObject);
                            Require(output.Text.Contains("Outcome: ", StringComparison.Ordinal) && output.Text.Contains("Omitted: 3", StringComparison.Ordinal)
                                && !output.Text.Contains("Watch preview unavailable:") && saves == 0, "A bounded preview was not drawn or was measured: saves=" + saves + " " + output.Text);
                        }
                        finally
                        {
                            values["telemetry.enabled"] = telemetry;
                            runspace.SessionStateProxy.InvokeProvider.Item.Remove("function:Send-QuietRequest", false);
                        }
                        File.Delete(stop);

                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        using (var held = new SpectreLiveSurface())
                        {
                            List<PSObject> plain = Dashboard(runspace, path, "@{UI=$true;Watch=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                            Require(plain.Count(item => item.BaseObject is WarningRecord warning && warning.Message.StartsWith("Watch UI unavailable: ", StringComparison.Ordinal)) == 1
                                && plain.Count(item => item.BaseObject is not WarningRecord) == 3, "A refused dashboard did not fall back to pipeline output: " + plain.Count);
                        }
                        File.Delete(stop);

                        Spectre.Console.AnsiConsole.Console = SpectreConsole(output, interactive: false);
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        List<PSObject> redirected = Dashboard(runspace, path, "@{UI=$true;Watch=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                        Require(redirected.Count == 3 && redirected.All(item => item.BaseObject is not WarningRecord), "A non-interactive console did not write plain results: " + redirected.Count);
                        File.Delete(stop);
                    }
                    finally { Unregister(); File.Delete(stop); }

                    Spectre.Console.AnsiConsole.Console = SpectreConsole(output, interactive: true);
                    DeliveryCmdletCases.Script(runspace, "param($stop, $fail) $global:failCycles = 0; Register-QuietHandler 'probe-watch-fail' @{Binary='" + binary
                        + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) $global:failCycles++; if ($global:failCycles -eq 1) { [IO.File]::WriteAllText($fail, '') }; if ($global:failCycles -ge 3) { [IO.File]::WriteAllText($stop, '') }; $global:failCycles}}", stop, fail);
                    try
                    {
                        List<PSObject> stopped = Dashboard(runspace, path, "@{UI=$true;Watch=[timespan]::FromMilliseconds(400);CancellationFile=$args[2];HandlerId='probe-watch-fail'}", stop);
                        Require(stopped.Count(item => item.BaseObject is WarningRecord warning && warning.Message.StartsWith("Watch UI stopped: ", StringComparison.Ordinal)) == 1
                            && stopped.Count(item => item.BaseObject is not WarningRecord) >= 1, "A failing dashboard did not fall back to pipeline output: " + stopped.Count);
                    }
                    finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-watch-fail; $global:failCycles = $null"); File.Delete(stop); File.Delete(fail); }
                    // The failed dashboard ended its live session, so a new one can start.
                    using (new SpectreLiveSurface()) { }
                }
                finally
                {
                    (WatchConsole.InputRedirected, WatchConsole.OutputRedirected, WatchConsole.KeyAvailable, WatchConsole.ReadKey) = saved;
                    Spectre.Console.AnsiConsole.Console = console;
                }
                return Task.CompletedTask;
            });

            await run("a call nested in a Watch cycle is cancelled with the cycle", () =>
            {
                // The inner call would run until its own deadline unless it inherits the cycle's cancellation check.
                string[] hang = [EngineCaseHost.FileName, .. EngineCaseHost.PrefixArguments, EngineDiagnosticsCases.StubArgument, "hang"];
                DeliveryCmdletCases.Script(runspace, "param($hang) $global:watchHang = $hang; Register-QuietHandler 'probe-nested' @{Binary='" + binary
                    + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) $o = Read-QuietArguments -Arguments (@('-AsObject','-TimeoutSeconds',20,'-StdOut',{},'--') + $global:watchHang); (Invoke-QuietCall $o).Outcome}}", [hang]);
                try
                {
                    using var source = new CancellationTokenSource(TimeSpan.FromMilliseconds(1500));
                    List<PSObject> results = Watch(runspace, path, "@{Watch=[timespan]::FromSeconds(30);CancellationToken=$args[2];HandlerId='probe-nested'}", source.Token);
                    Require(results.Count == 1 && Equals(DeliveryCmdletCases.Member(results[0], "Data"), "Cancelled"), "The nested call outlived its Watch: " + string.Join(",", results.Select(result => DeliveryCmdletCases.Member(result, "Data"))));
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-nested; $global:watchHang = $null"); }
                return Task.CompletedTask;
            });

            await run("Watch is refused inside a call, during a recall and for keypresses without console input", () =>
            {
                QuietCallState.Push(new QuietRuntime());
                try { DeliveryCmdletCases.Expect(runspace, "WatchRequiresTopLevelInvocation", "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;Watch=[timespan]::FromSeconds(1)}", path); }
                finally { QuietCallState.Pop(); }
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

    /// <summary>Runs one dashboard Watch call without an output format, bounded to a minute; warnings join the output.</summary>
    private static List<PSObject> Dashboard(Runspace runspace, string path, string options, params object[] extra)
    {
        using var bound = new CancellationTokenSource(TimeSpan.FromMinutes(1));
        return DeliveryCmdletCases.Script(runspace, "$o = " + options + "; $o.FilePath = $args[0]; $o.Environment = @{}; $o.CancellationToken = $args[1]; Invoke-QuietCall $o 3>&1",
            [path, bound.Token, .. extra]);
    }

    /// <summary>Creates a Spectre console that writes into the given writer.</summary>
    private static Spectre.Console.IAnsiConsole SpectreConsole(TextWriter writer, bool interactive)
    {
        var console = Spectre.Console.AnsiConsole.Create(new Spectre.Console.AnsiConsoleSettings
        {
            Ansi = Spectre.Console.AnsiSupport.Yes,
            Interactive = interactive ? Spectre.Console.InteractionSupport.Yes : Spectre.Console.InteractionSupport.No,
            Out = new Spectre.Console.AnsiConsoleOutput(writer),
            // Default enrichers turn a CI host (GITHUB_ACTIONS, TF_BUILD...) non-interactive and would override Interactive.
            Enrichment = new Spectre.Console.ProfileEnrichment { UseDefaultEnrichers = false },
        });
        // The heading names the full runner path: a wide viewport keeps the trigger text unclipped.
        console.Profile.Width = 1000;
        console.Profile.Height = 60;
        return console;
    }

    /// <summary>Collects console text and fails every write once its flag file exists.</summary>
    private sealed class FailingWriter(string flag) : StringWriter
    {
        private readonly object sync = new();
        /// <summary>Text written so far.</summary>
        internal string Text { get { lock (sync) return ToString(); } }
        /// <summary>Forgets the text written so far.</summary>
        internal void Clear() { lock (sync) GetStringBuilder().Clear(); }
        /// <inheritdoc />
        public override void Write(char value) { lock (sync) { Fail(); base.Write(value); } }
        /// <inheritdoc />
        public override void Write(string? value) { lock (sync) { Fail(); base.Write(value); } }
        /// <inheritdoc />
        public override void Write(char[] buffer, int index, int count) { lock (sync) { Fail(); base.Write(buffer, index, count); } }
        private void Fail() { if (File.Exists(flag)) throw new IOException("SyntheticConsoleFailure"); }
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
