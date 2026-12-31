using System.Diagnostics;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Quietly.Cmdlets;

/// <summary>Watch cycles of the invocation cmdlet without a console: interval, file changes, idle poll, cancellation and refusals.</summary>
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
        // It also notes what its runtime says of each cycle: the trigger, the number of changes and the overflow.
        void Register() => DeliveryCmdletCases.Script(runspace, "param($stop) $global:watchCycles = 0; $global:watchStop = $stop; $global:watchSeen = [Collections.Generic.List[string]]::new(); Register-QuietHandler 'probe-watch' @{Binary='" + binary
            + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) $global:watchCycles++; $global:watchSeen.Add(\"$($rt.Watch.Trigger) $($rt.Watch.Changes.Count) $($rt.Watch.Overflow)\");"
            + " if ($global:watchCycles -ge 3) { [IO.File]::WriteAllText($global:watchStop, '') }; $global:watchCycles}}", stop);
        void Unregister() => DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-watch; $global:watchCycles = $null; $global:watchStop = $null; $global:watchSeen = $null");
        // What the handler noted since the last question.
        string Seen() => (string)DeliveryCmdletCases.Script(runspace, "$global:watchSeen -join ','; $global:watchSeen.Clear()").Single().BaseObject;
        try
        {
            await run("Watch repeats a call at its interval until the cancellation file appears", () =>
            {
                Register();
                try
                {
                    List<PSObject> results = Watch(runspace, path, "@{Timer=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                    Require(string.Join(",", results.Select(result => DeliveryCmdletCases.Member(result, "Data"))) == "1,2,3", "Watch cycles: " + results.Count);
                    // Each cycle knows what started it; without a watched path it has no change to tell.
                    string seen = Seen();
                    Require(seen == "Start 0 False,Timer 0 False,Timer 0 False", "The cycles did not read their trigger: " + seen);
                    Require(QuietCallState.Depth == 0, "Watch leaked a call");
                    List<PSObject> none = Watch(runspace, path, "@{Timer=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                    Require(none.Count == 0, "Watch ran although cancellation was already requested");
                    File.Delete(stop);
                    DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                    using var yamlBound = new CancellationTokenSource(TimeSpan.FromMinutes(1));
                    List<PSObject> documents = DeliveryCmdletCases.Script(runspace, "Invoke-QuietCall @{Timer=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch';FilePath=$args[0];Environment=@{};"
                        + "AsYaml=$true;MaxItems=5;MaxOutputBytes=4096;Tokenizer='off';CancellationToken=$args[1]}", path, yamlBound.Token, stop);
                    Require(documents.Count == 3 && documents.All(item => item.BaseObject is string text && text.StartsWith("---\n", StringComparison.Ordinal)), "Watched YAML results did not start documents: " + documents.Count);
                }
                finally { Unregister(); File.Delete(stop); }
                return Task.CompletedTask;
            });

            await run("Watch stops after an unsupported call and waits on the idle poll until its token is cancelled", () =>
            {
                List<PSObject> unsupported = Watch(runspace, path, "@{Timer=[timespan]::FromMilliseconds(1)}");
                Require(unsupported.Count == 1 && Equals(DeliveryCmdletCases.Member(unsupported[0], "Outcome"), "Unsupported"), "An unsupported call was watched again");
                Register();
                try
                {
                    using var source = new CancellationTokenSource();
                    source.CancelAfter(TimeSpan.FromMilliseconds(300));
                    List<PSObject> idle = Watch(runspace, path, "@{Timer=$null;CancellationToken=$args[2];HandlerId='probe-watch'}", source.Token);
                    Require(idle.Count == 1 && source.IsCancellationRequested, "An idle Watch did not wait for its token: " + idle.Count);
                    using var late = new CancellationTokenSource();
                    late.CancelAfter(TimeSpan.FromMilliseconds(300));
                    List<PSObject> interval = Watch(runspace, path, "@{Timer=[timespan]::FromSeconds(30);CancellationToken=$args[2];HandlerId='probe-watch'}", late.Token);
                    Require(interval.Count == 1, "A cancelled interval wait ran another cycle");
                }
                finally { Unregister(); }
                return Task.CompletedTask;
            });

            await run("Watch starts no cycle when it is cancelled between a trigger and the cycle", () =>
            {
                var saved = (WatchConsole.InputRedirected, WatchConsole.KeyAvailable, WatchConsole.ReadKey);
                Register();
                try
                {
                    using var source = new CancellationTokenSource();
                    WatchConsole.InputRedirected = () => false;
                    WatchConsole.KeyAvailable = () => true;
                    // Reading the key is the last thing the wait does before it names its trigger.
                    WatchConsole.ReadKey = source.Cancel;
                    List<PSObject> results = Watch(runspace, path, "@{KeyPress=$true;CancellationToken=$args[2];HandlerId='probe-watch'}", source.Token);
                    Require(source.IsCancellationRequested && results.Count == 1, "A cancelled Watch ran the cycle of its last trigger: " + results.Count);
                }
                finally
                {
                    (WatchConsole.InputRedirected, WatchConsole.KeyAvailable, WatchConsole.ReadKey) = saved;
                    Unregister();
                }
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
                        List<PSObject> drawn = Dashboard(runspace, path, "@{UI=$true;Timer=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                        Require(drawn.Count == 0, "A dashboard Watch also wrote its results: " + drawn.Count);
                        Require(output.Text.Contains("| every 30 ms | Ctrl+C to stop") && output.Text.Contains("| Success"), "The dashboard heading or status was not drawn: " + output.Text);
                        File.Delete(stop);
                        // Under a redaction the heading, which holds the command line, waits for the first cycle to read it and is drawn masked.
                        // The callback is slow on purpose: the dashboard would tick several times before the value is registered.
                        output.Clear();
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        Dashboard(runspace, path, "@{UI=$true;Timer=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch';ArgumentList=@('tok-s3cret');"
                            + "Redact={param($e,$r) if ($e.Stream -eq 'command') { [Threading.Thread]::Sleep(250); $r.Redact('s3cret','token') }}}", stop);
                        Require(output.Text.Contains("tok-[REDACTED:token] | every 30 ms | Ctrl+C to stop", StringComparison.Ordinal) && output.Text.Contains("| Success", StringComparison.Ordinal)
                            && !output.Text.Contains("s3cret", StringComparison.Ordinal), "A redacted Watch heading: " + output.Text);
                        File.Delete(stop);
                        output.Clear();
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        _ = Seen();
                        Dashboard(runspace, path, "@{UI=$true;Timer=[timespan]::FromSeconds(30);KeyPress=$true;CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                        Require(output.Text.Contains("| every 30000 ms or press any key |") && keys == 2, "A keypress did not trigger the next cycle: " + keys);
                        string pressed = Seen();
                        Require(pressed == "Start 0 False,KeyPress 0 False,KeyPress 0 False", "The cycles did not read their keypress: " + pressed);
                        File.Delete(stop);
                        // A watched path joins the heading between the interval and the key. The stop file lies outside it.
                        string watched = Path.Combine(directory, "heading");
                        Directory.CreateDirectory(watched);
                        output.Clear();
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        Dashboard(runspace, path, "@{UI=$true;Timer=[timespan]::FromSeconds(30);Watch=$args[3];KeyPress=$true;CancellationFile=$args[2];HandlerId='probe-watch'}", stop, watched);
                        Require(output.Text.Contains("| every 30000 ms or on file changes or press any key |"), "The heading did not name the three triggers: " + output.Text);
                        File.Delete(stop);
                        output.Clear();
                        // Alone, a watched path has nothing to start a second cycle here: the handler stops at its first one.
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 2");
                        Dashboard(runspace, path, "@{UI=$true;Watch=$args[3];CancellationFile=$args[2];HandlerId='probe-watch'}", stop, watched);
                        Require(output.Text.Contains("| on file changes | Ctrl+C to stop"), "The heading did not name the file changes: " + output.Text);
                        File.Delete(stop);
                        output.Clear();
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        Dashboard(runspace, path, "@{UI=$true;KeyPress=$true;MaxItems='many';CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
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
                            Dashboard(runspace, path, "@{UI=$true;KeyPress=$true;MaxItems=5;MaxOutputBytes=4096;Projection={param($d) 1..8};CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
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
                            List<PSObject> plain = Dashboard(runspace, path, "@{UI=$true;Timer=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                            Require(plain.Count(item => item.BaseObject is WarningRecord warning && warning.Message.StartsWith("Watch UI unavailable: ", StringComparison.Ordinal)) == 1
                                && plain.Count(item => item.BaseObject is not WarningRecord) == 3, "A refused dashboard did not fall back to pipeline output: " + plain.Count);
                        }
                        File.Delete(stop);

                        Spectre.Console.AnsiConsole.Console = SpectreConsole(output, interactive: false);
                        DeliveryCmdletCases.Script(runspace, "$global:watchCycles = 0");
                        List<PSObject> redirected = Dashboard(runspace, path, "@{UI=$true;Timer=[timespan]::FromMilliseconds(30);CancellationFile=$args[2];HandlerId='probe-watch'}", stop);
                        Require(redirected.Count == 3 && redirected.All(item => item.BaseObject is not WarningRecord), "A non-interactive console did not write plain results: " + redirected.Count);
                        File.Delete(stop);
                    }
                    finally { Unregister(); File.Delete(stop); }

                    Spectre.Console.AnsiConsole.Console = SpectreConsole(output, interactive: true);
                    DeliveryCmdletCases.Script(runspace, "param($stop, $fail) $global:failCycles = 0; Register-QuietHandler 'probe-watch-fail' @{Binary='" + binary
                        + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) $global:failCycles++; if ($global:failCycles -eq 1) { [IO.File]::WriteAllText($fail, '') }; if ($global:failCycles -ge 3) { [IO.File]::WriteAllText($stop, '') }; $global:failCycles}}", stop, fail);
                    try
                    {
                        List<PSObject> stopped = Dashboard(runspace, path, "@{UI=$true;Timer=[timespan]::FromMilliseconds(400);CancellationFile=$args[2];HandlerId='probe-watch-fail'}", stop);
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
                    + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) $o = Read-QuietArguments -Arguments (@('-AsObject','-TimeoutSeconds',20,'-OnStdOut',{},'--') + $global:watchHang); (Invoke-QuietCall $o).Outcome}}", [hang]);
                try
                {
                    using var source = new CancellationTokenSource(TimeSpan.FromMilliseconds(1500));
                    List<PSObject> results = Watch(runspace, path, "@{Timer=[timespan]::FromSeconds(30);CancellationToken=$args[2];HandlerId='probe-nested'}", source.Token);
                    Require(results.Count == 1 && Equals(DeliveryCmdletCases.Member(results[0], "Data"), "Cancelled"), "The nested call outlived its Watch: " + string.Join(",", results.Select(result => DeliveryCmdletCases.Member(result, "Data"))));
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-nested; $global:watchHang = $null"); }
                return Task.CompletedTask;
            });

            await run("Watch runs a cycle when a file changes under its path, and OnWatch, the cycle and its nested calls read the same batch", () =>
            {
                string parent = Path.Combine(directory, "cycle"), tree = Path.Combine(parent, "tree"), a = Path.Combine(tree, "a.txt");
                Directory.CreateDirectory(tree);
                Followed followed = Follow(runspace, path, stop, "@{Watch=$extra[0];OnWatch={param($watch) $global:fsNotified.Add($watch)}}", [tree],
                    (() => File.WriteAllText(a, "one"), change => change.Kind == "Created" && change.Path == a),
                    (() => File.AppendAllText(a, "two"), change => change.Kind == "Updated" && change.Path == a));
                // Windows refuses to rename a directory while a watcher is open below it; elsewhere the rename always works.
                Require(Renamed(parent, parent + "-moved"), "A finished Watch still held its directory");
                Require(followed.Error is null && followed.Finished, "The file changes did not run their cycles: " + followed);
                WatchBatch first = followed.Batches[0];
                Require(first.Trigger == "Start" && first.Changes.Count == 0 && !first.Overflow, "The first cycle did not start empty: " + followed);
                Require(followed.Batches.Skip(1).All(batch => batch.Trigger == "FileSystem" && batch.Changes.Count > 0 && !batch.Overflow), "A later cycle had another trigger or no change: " + followed);
                // OnWatch is told of every batch that holds changes, before its cycle, and of no other.
                Require(followed.Notified.Count == followed.Batches.Count - 1 && followed.Notified.Select((batch, index) => ReferenceEquals(batch, followed.Batches[index + 1])).All(same => same),
                    "OnWatch did not receive the batch of each cycle: " + followed.Notified.Count + " for " + followed);
                Require(followed.Nested.Count == followed.Batches.Count && followed.Nested.Select((batch, index) => ReferenceEquals(batch, followed.Batches[index])).All(same => same),
                    "A nested call did not read the batch of its cycle: " + followed.Nested.Count + " for " + followed);
                Require(followed.Results == followed.Batches.Count && QuietCallState.Depth == 0, "The cycles did not deliver one result each, or leaked a call: " + followed.Results);

                // Outside a repetition a runtime has no batch.
                var alone = new List<object?> { "unset" };
                Func<QuietRuntime, object?> note = runtime => alone[0] = runtime.Watch;
                DeliveryCmdletCases.Script(runspace, "param($note) $global:fsNote = $note; Register-QuietHandler 'probe-fs-alone' @{Binary='" + binary
                    + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) $null = $global:fsNote.Invoke($rt); 1}}", note);
                try { DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-fs-alone'}", path); }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-fs-alone; $global:fsNote = $null"); }
                Require(alone[0] is null, "A call outside a repetition read a batch: " + alone[0]);
                return Task.CompletedTask;
            });

            await run("Watch waits for its quiet period, and a cycle of another trigger takes the changes that wait", () =>
            {
                string tree = Path.Combine(directory, "settle"), a = Path.Combine(tree, "a.txt"), b = Path.Combine(tree, "b.txt");
                Directory.CreateDirectory(tree);
                Followed quiet = Follow(runspace, path, stop, "@{Watch=$extra[0];WatchSettle=[timespan]::FromMilliseconds(600)}", [tree],
                    (() => File.WriteAllText(a, "one"), change => change.Kind == "Created" && change.Path == a));
                Require(quiet.Error is null && quiet.Finished && quiet.Batches[^1].Trigger == "FileSystem", "The file change did not run its cycle: " + quiet);
                Require(quiet.Waits[0] >= TimeSpan.FromMilliseconds(600), "The cycle did not wait for its quiet period: " + quiet.Waits[0].TotalMilliseconds + " ms");
                File.Delete(stop);

                // With a quiet period of thirty seconds the change cannot start a cycle itself: the interval does, and its cycle takes the change.
                Followed taken = Follow(runspace, path, stop, "@{Watch=$extra[0];WatchSettle=[timespan]::FromSeconds(30);Timer=[timespan]::FromMilliseconds(300)}", [tree],
                    (() => File.WriteAllText(b, "one"), change => change.Kind == "Created" && change.Path == b));
                Require(taken.Error is null && taken.Finished, "The interval did not run the cycle that takes the change: " + taken);
                Require(taken.Batches.Skip(1).All(batch => batch.Trigger == "Timer") && taken.Batches.Any(batch => batch.Changes.Any(change => change.Path == b)),
                    "The waiting change was not taken by the cycle of the interval: " + taken);
                return Task.CompletedTask;
            });

            await run("Watch refuses a missing path, a value that is no path, a bad pattern, and an OnWatch that fails or writes", () =>
            {
                string tree = Path.Combine(directory, "refused"), a = Path.Combine(tree, "a.txt"), missing = Path.Combine(directory, "missing");
                Directory.CreateDirectory(tree);
                const string call = "param($path, $watch, $more) $o = @{FilePath=$path;Environment=@{};AsObject=$true;Watch=$watch}; foreach ($key in $more.Keys) { $o[$key] = $more[$key] }; Invoke-QuietCall $o";
                DeliveryCmdletCases.Expect(runspace, "WatchPathNotFound: " + missing, call, path, missing, new System.Collections.Hashtable());
                DeliveryCmdletCases.Expect(runspace, "InvalidWatchPath", call, path, TimeSpan.FromMilliseconds(200), new System.Collections.Hashtable());
                DeliveryCmdletCases.Expect(runspace, "InvalidWatchPattern: !", call, path, tree, new System.Collections.Hashtable { ["WatchSkip"] = "!" });
                DeliveryCmdletCases.Expect(runspace, "InvalidWatchPattern: [", call, path, tree, new System.Collections.Hashtable { ["WatchOnly"] = "[" });
                DeliveryCmdletCases.Expect(runspace, "WatchPatternFileNotFound: " + missing, call, path, tree, new System.Collections.Hashtable { ["WatchSkipFromFile"] = missing });
                DeliveryCmdletCases.Expect(runspace, "WatchPatternFileNotFound: " + missing, call, path, tree, new System.Collections.Hashtable { ["WatchOnlyFromFile"] = missing });

                // The former interval form now names a path, which does not exist: it stops before the command runs.
                string former = "";
                try { DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall (Read-QuietArguments -Arguments @('-AsObject','-Watch','200ms','--',$path))", path); }
                catch (Exception error) { former = Quietly.ConfigurationService.Innermost(error).Message; }
                Require(former.StartsWith("WatchPathNotFound: ", StringComparison.Ordinal) && former.EndsWith(Path.DirectorySeparatorChar + "200ms", StringComparison.Ordinal), "The former interval form was not refused as a missing path: " + former);

                Followed failing = Follow(runspace, path, stop, "@{Watch=$extra[0];OnWatch={ throw 'boom' }}", [tree],
                    (() => File.WriteAllText(a, "one"), _ => false));
                Require(failing.Error == "OnWatchFailed: boom" && failing.Batches.Count == 1, "A failing OnWatch did not stop the repetition before its cycle: " + failing);
                Followed writing = Follow(runspace, path, stop, "@{Watch=$extra[0];OnWatch={ 1 }}", [tree],
                    (() => File.AppendAllText(a, "two"), _ => false));
                Require(writing.Error == "CallbackUnexpectedOutput" && writing.Batches.Count == 1, "An OnWatch that writes output was not refused: " + writing);
                Require(QuietCallState.Depth == 0, "A refused repetition leaked a call");

                if (OperatingSystem.IsWindows())
                {
                    // Windows only: removing the watched folder ends its watcher, and the repetition stops with the reason.
                    string lost = Path.Combine(directory, "lost");
                    Directory.CreateDirectory(lost);
                    Followed ended = Follow(runspace, path, stop, "@{Watch=$extra[0]}", [lost], (() => Directory.Delete(lost), _ => false));
                    Require(ended.Error is { } reason && reason.StartsWith("WatchUnavailable: " + lost + ": ", StringComparison.Ordinal), "A lost folder did not stop the repetition: " + ended);
                }
                return Task.CompletedTask;
            });

            await run("Watch is refused inside a call, during a recall and for keypresses without console input", () =>
            {
                QuietCallState.Push(new QuietRuntime());
                try { DeliveryCmdletCases.Expect(runspace, "WatchRequiresTopLevelInvocation", "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;Timer=[timespan]::FromSeconds(1)}", path); }
                finally { QuietCallState.Pop(); }
                QuietCallState.RecallDepth++;
                try { DeliveryCmdletCases.Expect(runspace, "WatchRequiresTopLevelInvocation", "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;Timer=[timespan]::FromSeconds(1)}", path); }
                finally { QuietCallState.RecallDepth--; }
                if (Console.IsInputRedirected)
                    DeliveryCmdletCases.Expect(runspace, "KeyPressRequiresConsoleInput", "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;KeyPress=$true}", path);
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

    /// <summary>Renames a directory, within two seconds: another program, such as a virus scanner, can hold a new file for a moment.</summary>
    private static bool Renamed(string from, string to)
    {
        for (int attempt = 0; attempt < 20; attempt++)
        {
            try { Directory.Move(from, to); return true; }
            catch (IOException) { Thread.Sleep(100); }
        }
        return false;
    }

    /// <summary>What one Watch call on real files did.</summary>
    /// <param name="Batches">The batch each cycle read from its runtime.</param>
    /// <param name="Notified">What OnWatch received, when the options store it in $global:fsNotified.</param>
    /// <param name="Nested">The batch a call nested in each cycle read.</param>
    /// <param name="Waits">For each step, the time from its change to the cycle that read it.</param>
    /// <param name="Results">Number of delivered results.</param>
    /// <param name="Finished">True when every step was seen and the last cycle asked to stop.</param>
    /// <param name="Error">The code the call failed with, or null.</param>
    private sealed record Followed(List<WatchBatch> Batches, List<object?> Notified, List<WatchBatch?> Nested, List<TimeSpan> Waits, int Results, bool Finished, string? Error)
    {
        /// <inheritdoc />
        public override string ToString() => $"finished={Finished} error={Error} " + string.Join(" / ", Batches.Select(batch =>
            batch.Trigger + (batch.Overflow ? " overflow" : "") + "[" + string.Join(", ", batch.Changes.Select(change => change.Kind + " " + Path.GetFileName(change.Path))) + "]"));
    }

    /// <summary>Runs one Watch call on real files, bounded to thirty seconds. Every cycle notes its batch; once the change of the
    /// previous step has been read, the cycle performs the next step, and after the last one it asks for cancellation.</summary>
    /// <param name="runspace">Runspace exposing the invocation and handler cmdlets.</param>
    /// <param name="path">Runner binary, which the probe handlers match.</param>
    /// <param name="stop">Cancellation file; deleted before the call.</param>
    /// <param name="options">Hashtable literal of the Watch options; it reads its values from $extra.</param>
    /// <param name="extra">Values for the options.</param>
    /// <param name="steps">What to change on disk, and the change that shows the cycle read it.</param>
    private static Followed Follow(Runspace runspace, string path, string stop, string options, object[] extra, params (Action Act, Func<WatchChange, bool> Seen)[] steps)
    {
        string binary = Path.GetFileNameWithoutExtension(path);
        var batches = new List<WatchBatch>();
        var nested = new List<WatchBatch?>();
        var notified = new List<object?>();
        var waits = new List<TimeSpan>();
        var since = new List<WatchChange>();
        var clock = new Stopwatch();
        int next = 0;
        bool finished = false;
        Func<QuietRuntime, object?> inner = runtime => { nested.Add(runtime.Watch); return 0; };
        Func<QuietRuntime, object?> cycle = runtime =>
        {
            WatchBatch batch = runtime.Watch ?? throw new InvalidOperationException("A cycle had no batch");
            batches.Add(batch);
            since.AddRange(batch.Changes);
            if (next > 0 && !since.Any(steps[next - 1].Seen)) return batches.Count;
            if (next > 0) waits.Add(clock.Elapsed);
            since.Clear();
            if (next == steps.Length)
            {
                finished = true;
                File.WriteAllText(stop, "");
            }
            else
            {
                clock.Restart();
                steps[next++].Act();
            }
            return batches.Count;
        };
        const string probe = "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) ";
        File.Delete(stop);
        DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-fs' @{Binary='" + binary + probe
            + "$null = Invoke-QuietCall @{FilePath=$global:fsPath;Environment=@{};AsObject=$true;HandlerId='probe-fs-inner'}; $global:fsCycle.Invoke($rt)}};"
            + " Register-QuietHandler 'probe-fs-inner' @{Binary='" + binary + probe + "$global:fsInner.Invoke($rt)}}");
        try
        {
            using var bound = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            int results = 0;
            string? code = null;
            try
            {
                results = DeliveryCmdletCases.Script(runspace, "param($path, $token, $stop, $cycle, $inner, $notified, $extra) $global:fsPath = $path; $global:fsCycle = $cycle; $global:fsInner = $inner; $global:fsNotified = $notified;"
                    + " $o = " + options + "; $o.FilePath = $path; $o.Environment = @{}; $o.AsObject = $true; $o.CancellationToken = $token; $o.CancellationFile = $stop; $o.HandlerId = 'probe-fs'; Invoke-QuietCall $o",
                    [path, bound.Token, stop, cycle, inner, notified, extra]).Count;
            }
            catch (Exception error) { code = Quietly.ConfigurationService.Innermost(error).Message; }
            return new Followed(batches, notified.Select(item => item is PSObject wrapped ? wrapped.BaseObject : item).ToList(), nested, waits, results, finished, code);
        }
        finally
        {
            DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-fs; Unregister-QuietHandler probe-fs-inner; $global:fsPath = $null; $global:fsCycle = $null; $global:fsInner = $null; $global:fsNotified = $null");
            File.Delete(stop);
        }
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
