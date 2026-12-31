using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text.Json;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Native calls of the invocation cmdlet against the stub child: input, callbacks, interaction, cancellation, exit and recall.</summary>
internal static class NativeCmdletCases
{
    /// <summary>Runs the native cases on the shared runspace; telemetry must already be disabled.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace exposing Read-QuietArguments and Invoke-QuietCall.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quiet-native-cmdlets-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        object? database = null;
        var setup = new CaseSetup(() =>
        {
            database = CaseSetup.Settings["telemetry.database"];
            CaseSetup.Settings["telemetry.database"] = Path.Combine(directory, "gains.sqlite");
        });
        run = setup.Wrap(run);
        // Handler plans and companion commands run the echo stub with these arguments, after the executable.
        DeliveryCmdletCases.Script(runspace, "param($command) $global:quietStub = $command[1..($command.Count - 1)]; $global:quietCleaned = 0", [StubCommand("echo")]);
        try
        {
            await run("a native call feeds its text input, analyses both streams and keeps the completion value", () =>
            {
                Reset(runspace);
                PSObject result = Native(runspace, "echo", "'-InputText','hello','-SuccessExitCodes',@(7),'-OnOutput',{param($e) [void]$global:quietNative.Add(\"$($e.Stream)=$($e.Text)\")},'-OnStdErr',{param($e) [void]$global:quietNative.Add('E')},'-OnComplete',{param($rt) 'done'}");
                Require(Text(result, "Outcome") == "Success" && Text(result, "Data") == "done" && Text(result, "ExitCode") == "7", "Echo: " + Dump(result));
                Require(Echo(runspace).Input == "hello" && Collected(runspace).Contains("stderr=err") && Collected(runspace).Contains("E"), "Streams: " + string.Join("|", Collected(runspace)));
                var sources = (IDictionary)((IDictionary)PSObject.AsPSObject(DeliveryCmdletCases.Member(result, "Internal")!).BaseObject)["Sources"]!;
                var source = (IDictionary)sources.Values.Cast<object>().Single();
                Require(Equals(source["Role"], "Business") && Convert.ToInt64(source["StdinBytesWritten"]) == 5 && source["Complete"] is true, "The source summary lost a field");
                return Task.CompletedTask;
            });

            await run("a native call writes byte input in several blocks, frames records and hands raw stderr bytes", () =>
            {
                Reset(runspace);
                PSObject result = Native(runspace, "echo", "'-InputBytes',[byte[]]::new(40000),'-SuccessExitCodes',@(7),'-RecordByte',44,'-StdErrEncoding','Bytes','-OnOutput',{param($e) [void]$global:quietNative.Add(\"$($e.Stream)=$($e.Kind)=$($e.ByteCount)=$($e.Text)\")},'-OnComplete',{}");
                Require(Text(result, "Outcome") == "Success" && DeliveryCmdletCases.Member(result, "Data") is null, "Bytes: " + Dump(result));
                List<string> events = Collected(runspace);
                Require(events.Count(item => item.StartsWith("stdout=Text==", StringComparison.Ordinal)) >= 7 && events.Contains("stderr=Bytes=3="), "Records: " + string.Join("|", events.Take(12)));
                return Task.CompletedTask;
            });

            await run("an interaction writes and closes the input, and its failures cancel the call with InteractionFailed", () =>
            {
                Reset(runspace);
                PSObject result = Native(runspace, "echo", "'-Interaction',{param($rt) $rt.WriteText('ab'); $rt.WriteBytes([byte[]](99)); $rt.CompleteInput()},'-SuccessExitCodes',@(7),'-OnStdOut',{param($e) [void]$global:quietNative.Add(\"$($e.Stream)=$($e.Text)\")}");
                Require(Text(result, "Outcome") == "Success" && Echo(runspace).Input == "abc", "Interaction: " + Dump(result));
                foreach (var (interaction, message) in new[] {
                    ("{param($rt) $rt.CompleteInput(); $rt.WriteText('x')}", "InputAlreadyClosed"), ("{param($rt) 'noise'}", "InteractionUnexpectedOutput"),
                    ("'text'", "InteractionMustBeScriptBlock"), ("{param($rt) $rt.Resize(100, 30)}", "TerminalResizeUnavailable") })
                {
                    PSObject failed = Native(runspace, "echo", "'-Interaction'," + interaction + ",'-SuccessExitCodes',@(7),'-OnStdOut',{}");
                    Require(Text(failed, "Outcome") != "Success" && Dump(failed).Contains("InteractionFailed:", StringComparison.Ordinal) && Dump(failed).Contains(message, StringComparison.Ordinal), message + ": " + Dump(failed));
                }
                return Task.CompletedTask;
            });

            await run("a native call reads an input file and fails on a missing one", () =>
            {
                Reset(runspace);
                string input = Path.Combine(directory, "input.txt");
                File.WriteAllText(input, "from file");
                PSObject result = Native(runspace, "echo", "'-InputPath',$args[1],'-SuccessExitCodes',@(7),'-OnStdOut',{param($e) [void]$global:quietNative.Add(\"$($e.Stream)=$($e.Text)\")}", input);
                Require(Text(result, "Outcome") == "Success" && Echo(runspace).Input == "from file", "Input file: " + Dump(result));
                PSObject missing = Native(runspace, "echo", "'-InputPath',$args[1],'-OnStdOut',{}", Path.Combine(directory, "missing.txt"));
                Require(Text(missing, "Outcome") != "Success", "A missing input file was accepted: " + Dump(missing));
                return Task.CompletedTask;
            });

            await run("a native call is cancelled by its token or file and stopped by an exit request from a callback", () =>
            {
                using var source = new CancellationTokenSource(TimeSpan.FromMilliseconds(300));
                PSObject token = Native(runspace, "hang", "'-CancellationToken',$args[1],'-OnStdOut',{}", source.Token);
                Require(Text(token, "Outcome") == "Cancelled", "Token: " + Dump(token));
                string stop = Path.Combine(directory, "stop");
                File.WriteAllText(stop, "");
                PSObject file = Native(runspace, "hang", "'-CancellationFile',$args[1],'-OnStdOut',{}", stop);
                Require(Text(file, "Outcome") == "Cancelled", "File: " + Dump(file));
                PSObject exited = Native(runspace, "hang", "'-OnOutput',{param($e, $rt) $rt.Exit(5)}");
                Require(Text(exited, "RequestedExitCode") == "5", "Exit: " + Dump(exited));
                return Task.CompletedTask;
            });

            await run("a UI call draws live on an interactive console, prints plain lines otherwise and falls back while another live session runs", () =>
            {
                var console = Spectre.Console.AnsiConsole.Console;
                var buffer = new StringWriter();
                Spectre.Console.IAnsiConsole Create(bool interactive) => UiConsole(buffer, interactive);
                string tool = Path.GetFileName(EngineCaseHost.FileName);
                try
                {
                    Spectre.Console.AnsiConsole.Console = Create(interactive: true);
                    PSObject live = Native(runspace, "echo", "'-UI','-MaxLines',2,'-WorkingDirectory',$args[1],'-InputText','ui','-SuccessExitCodes',@(7),'-OnStdOut',{}", directory);
                    Require(Text(live, "Outcome") == "Success" && buffer.ToString().Contains($"Project: {Path.GetFileName(directory)} | Task: {tool}"), "Live UI: " + Dump(live) + " " + buffer);
                    buffer.GetStringBuilder().Clear();
                    using (var held = new SpectreLiveSurface())
                    {
                        PSObject fallback = Native(runspace, "echo", "'-UI','-InputText','ui','-SuccessExitCodes',@(7),'-OnStdOut',{}");
                        Require(Dump(fallback).Contains("UiRenderUnavailable:", StringComparison.Ordinal) && Phases(fallback).Contains("UiRenderUnavailable/Ui", StringComparison.Ordinal),
                            "A second live session did not fall back: " + Dump(fallback));
                    }
                    Require(buffer.ToString().Contains("Task: " + tool), "The fallback surface printed nothing: " + buffer);
                    Spectre.Console.AnsiConsole.Console = Create(interactive: false);
                    buffer.GetStringBuilder().Clear();
                    PSObject plain = Native(runspace, "echo", "'-UI','-InputText','ui','-SuccessExitCodes',@(7),'-OnStdOut',{}");
                    Require(Text(plain, "Outcome") == "Success" && buffer.ToString().Contains("Task: " + tool) && !buffer.ToString().Contains('\u001b'), "Plain UI: " + Dump(plain) + " " + buffer);
                }
                finally { Spectre.Console.AnsiConsole.Console = console; }
                return Task.CompletedTask;
            });

            await run("a redacted UI call draws its heading masked on a live console and on a plain one, and draws nothing when its redaction fails on the command line", () =>
            {
                var console = Spectre.Console.AnsiConsole.Console;
                var buffer = new StringWriter();
                string tool = Path.GetFileName(EngineCaseHost.FileName);
                // The dashboard names the working directory: here a directory whose name the caller hides.
                string hidden = Path.Combine(directory, "zq7kd-work");
                Directory.CreateDirectory(hidden);
                try
                {
                    foreach (bool interactive in new[] { true, false })
                    {
                        Spectre.Console.AnsiConsole.Console = UiConsole(buffer, interactive);
                        buffer.GetStringBuilder().Clear();
                        // The callback is slow on purpose: the dashboard would tick several times before the value is registered.
                        PSObject drawn = Native(runspace, "echo", "'-UI','-WorkingDirectory',$args[1],'-InputText','ui','-SuccessExitCodes',@(7),'-OnStdOut',{},"
                            + "'-Redact',{param($e,$r) if ($e.Stream -eq 'command') { [Threading.Thread]::Sleep(300); $r.Redact('zq7kd','dir') }}", hidden);
                        string shown = buffer.ToString();
                        Require(Text(drawn, "Outcome") == "Success" && shown.Contains("Project: [REDACTED:dir]-work | Task: " + tool, StringComparison.Ordinal) && !shown.Contains("zq7kd", StringComparison.Ordinal),
                            "A redacted dashboard, interactive " + interactive + ": " + Dump(drawn) + " " + shown);
                    }
                    // A callback that fails on the command line registered nothing: no frame may show what it would have hidden.
                    buffer.GetStringBuilder().Clear();
                    PSObject refused = Native(runspace, "echo", "'-UI','-WorkingDirectory',$args[1],'-InputText','ui','-SuccessExitCodes',@(7),'-OnStdOut',{},"
                        + "'-Redact',{param($e,$r) [Threading.Thread]::Sleep(300); throw 'refused'}", hidden);
                    Require(Dump(refused).Contains("RedactCallbackFailed", StringComparison.Ordinal) && !buffer.ToString().Contains("Project:", StringComparison.Ordinal) && !buffer.ToString().Contains("zq7kd", StringComparison.Ordinal),
                        "A dashboard whose redaction failed: " + Dump(refused) + " " + buffer);
                }
                finally { Spectre.Console.AnsiConsole.Console = console; }
                return Task.CompletedTask;
            });

            await run("an engine that fails mid-call leaves the child cancelled and drained, or its effect unknown, and a failed start unconfirmed", () =>
            {
                Native(runspace, "echo", "'-SuccessExitCodes',@(7),'-OnStdOut',{}");
                Require(QuietSession.Engine is not null, "No engine to forward to");
                // The seam forwards to the live engine and fails the chosen actions.
                PSObject Seamed(string failing, bool drain) => DeliveryCmdletCases.Script(runspace, "param($command, $failing, $drain) & { $global:seamFail = $false; "
                    + "function Send-QuietRequest { param($header, $payload) "
                    + "if ($header.Action -eq $failing) { throw 'seam start failed' }; if ($header.Action -eq 'start') { $global:seamFail = $true }; "
                    + "if ($header.Action -eq 'next' -and $global:seamFail) { throw 'seam read failed' }; if ($header.Action -eq 'cancel' -and $drain) { $global:seamFail = $false }; "
                    + "[Quietly.EngineClient]::Send([Quietly.QuietSession]::Engine, $header, $payload, 30) }; "
                    + "$o = Read-QuietArguments -Arguments (@('-AsObject','-OnStdOut',{},'--') + $command); Invoke-QuietCall $o }", [StubCommand("hang"), failing, drain]).Single();
                string Read(PSObject result, string path) => Convert.ToString(DeliveryCmdletCases.Script(runspace, "param($r) $r." + path, result).SingleOrDefault()?.BaseObject, System.Globalization.CultureInfo.InvariantCulture) ?? "";
                PSObject drained = Seamed("none", true);
                // A killed child exits with -1 on Windows and with 128 + SIGKILL on Unix.
                string killedExit = OperatingSystem.IsWindows() ? "-1" : "137";
                Require(Text(drained, "Outcome") == "Cancelled" && Dump(drained).Contains("InvocationFailed:seam read failed", StringComparison.Ordinal)
                    && Text(drained, "ExitCode") == killedExit,"Drained: " + Dump(drained) + " " + Read(drained, "Execution.EffectStatus"));
                PSObject unknown = Seamed("none", false);
                Require(Text(unknown, "Outcome") == "Failed" && Text(unknown, "ExitCode") == "" && Read(unknown, "Execution.EffectStatus") == "Unknown", "Undrained: " + Dump(unknown) + " " + Read(unknown, "Execution.EffectStatus"));
                PSObject unstarted = Seamed("start", false);
                Require(Text(unstarted, "Outcome") == "Failed" && Read(unstarted, "Execution.Native.EffectStatus") == "Unknown" && Read(unstarted, "Execution.Native.Error") == "NativeStartUnconfirmed",
                    "Unstarted: " + Dump(unstarted) + " " + Read(unstarted, "Execution.Native.Error"));
                return Task.CompletedTask;
            });

            await run("stopping the pipeline cancels the running native Watch cycle and starts no other", () =>
            {
                using var bound = new CancellationTokenSource(TimeSpan.FromMinutes(1));
                using var shell = PowerShell.Create(runspace);
                shell.AddScript("param($command, $token) $global:watchStarts = 0; $o = Read-QuietArguments -Arguments (@('-AsObject','-OnOutput',{param($e) $global:watchStarts++},'--') + $command); "
                    + "$o.Timer = [timespan]::FromMilliseconds(10); $o.CancellationToken = $token; Invoke-QuietCall $o").AddArgument(StubCommand("hang")).AddArgument(bound.Token);
                IAsyncResult pending = shell.BeginInvoke();
                Thread.Sleep(1500);
                // The stop cancels the running cycle, so the Watch ends long before the hanging child would exit by itself.
                var stopping = System.Diagnostics.Stopwatch.StartNew();
                shell.Stop();
                Require(pending.AsyncWaitHandle.WaitOne(TimeSpan.FromSeconds(20)) && stopping.Elapsed < TimeSpan.FromSeconds(20) && !bound.IsCancellationRequested, "The stopped Watch did not end promptly: " + stopping.Elapsed);
                Require(shell.InvocationStateInfo.State is PSInvocationState.Stopped or PSInvocationState.Completed, "Watch state: " + shell.InvocationStateInfo.State);
                Require(shell.Streams.Error.Count == 0, "Stopping reported an error: " + string.Join("; ", shell.Streams.Error));
                return Task.CompletedTask;
            });

            await run("a native call keeps an in-memory recall and saves a durable archive", () =>
            {
                PSObject memory = Native(runspace, "echo", "'-AsObject','-Recall','-InputText','m','-SuccessExitCodes',@(7),'-OnStdOut',{}");
                var capture = (RecallCapture)PSObject.AsPSObject(DeliveryCmdletCases.Member(memory, "Recall")!).BaseObject;
                Require(Text(memory, "Outcome") == "Success" && capture.RetainedBytes > 0 && capture.StoragePath is null, "Memory recall: " + Dump(memory));
                string root = Path.Combine(directory, "recalls");
                PSObject saved = Native(runspace, "echo", "'-AsObject','-SaveRecall','-Recall','-RecallName','native','-RecallRoot',$args[1],'-Zip','-Compress',1,'-InputText','s','-SuccessExitCodes',@(7),'-OnStdOut',{}", root);
                var durable = (RecallCapture)PSObject.AsPSObject(DeliveryCmdletCases.Member(saved, "Recall")!).BaseObject;
                Require(Text(saved, "Outcome") == "Success" && durable.RecallName == "native" && File.Exists(durable.StoragePath + ".zip"), "Saved recall: " + Dump(saved));
                return Task.CompletedTask;
            });

            await run("a durable recall that cannot be published or zipped fails the call, and calls that never start still save their recall", () =>
            {
                string root = Path.Combine(directory, "failing-recalls");
                // The completion callback replaces the manifest with a directory, so the final checkpoint cannot publish it.
                PSObject unpublished = Native(runspace, "echo", "'-SaveRecall','-RecallRoot',$args[1],'-InputText','s','-SuccessExitCodes',@(7),'-OnComplete',{param($r) $d = $r.RecallWriter.DirectoryPath; [IO.File]::Delete($d + '/manifest.json'); $null = [IO.Directory]::CreateDirectory($d + '/manifest.json')}", root);
                var failedRecall = (RecallCapture)PSObject.AsPSObject(DeliveryCmdletCases.Member(unpublished, "Recall")!).BaseObject;
                Require(Text(unpublished, "Outcome") == "Failed" && Dump(unpublished).Contains("RecallSaveFailed:", StringComparison.Ordinal) && failedRecall.State == "Failed", "An unpublished recall: " + Dump(unpublished));
                // A directory already holds the archive name, so the export fails after the recall was completed.
                PSObject unzipped = Native(runspace, "echo", "'-SaveRecall','-RecallRoot',$args[1],'-Zip','-InputText','s','-SuccessExitCodes',@(7),'-OnComplete',{param($r) $null = [IO.Directory]::CreateDirectory($r.RecallWriter.DirectoryPath + '.zip')}", root);
                var completedRecall = (RecallCapture)PSObject.AsPSObject(DeliveryCmdletCases.Member(unzipped, "Recall")!).BaseObject;
                Require(Text(unzipped, "Outcome") == "Failed" && Dump(unzipped).Contains("RecallSaveFailed:", StringComparison.Ordinal) && completedRecall.State == "Completed", "An unzipped recall: " + Dump(unzipped));
                PSObject unresolved = DeliveryCmdletCases.Script(runspace, "param($root) $o = Read-QuietArguments -Arguments @('-AsObject','-SaveRecall','-RecallRoot',$root,'-OnComplete',{},'--','no-such-tool-" + Guid.NewGuid().ToString("N") + "'); Invoke-QuietCall $o", root).Single();
                var unresolvedRecall = (RecallCapture)PSObject.AsPSObject(DeliveryCmdletCases.Member(unresolved, "Recall")!).BaseObject;
                Require(Text(unresolved, "Outcome") == "Failed" && unresolvedRecall.State == "Completed" && unresolvedRecall.SourceStatus is null && !unresolvedRecall.SourceComplete, "An unresolved call: " + Dump(unresolved));
                // The engine refuses a start whose transport the seam corrupted: nothing was started.
                PSObject refused = DeliveryCmdletCases.Script(runspace, "param($command, $root) & { function Send-QuietRequest { param($header, $payload) if ($header.Action -eq 'start') { $header.Transport = 'Bogus' }; "
                    + "[Quietly.EngineClient]::Send([Quietly.QuietSession]::Engine, $header, $payload, 30) }; "
                    + "$o = Read-QuietArguments -Arguments (@('-AsObject','-SaveRecall','-RecallRoot',$root,'-OnStdOut',{},'--') + $command); Invoke-QuietCall $o }", StubCommand("echo"), root).Single();
                var refusedRecall = (RecallCapture)PSObject.AsPSObject(DeliveryCmdletCases.Member(refused, "Recall")!).BaseObject;
                Require(Text(refused, "Outcome") == "Failed" && refusedRecall.SourceStatus is { EffectStatus: "NotStarted", ExitCode: null }, "A refused start: " + Dump(refused) + " " + refusedRecall.SourceStatus);
                return Task.CompletedTask;
            });

            await run("a root call replaces a broken engine before it starts", () =>
            {
                Native(runspace, "echo", "'-SuccessExitCodes',@(7),'-OnStdOut',{}");
                EngineConnection broken = QuietSession.Engine ?? throw new Exception("No engine to break");
                broken.Broken = true;
                PSObject fresh = Native(runspace, "echo", "'-SuccessExitCodes',@(7),'-OnStdOut',{}");
                Require(Text(fresh, "Outcome") == "Success" && QuietSession.Engine is { Broken: false } && !ReferenceEquals(QuietSession.Engine, broken), "A broken engine was reused: " + Dump(fresh));
                return Task.CompletedTask;
            });

            await run("call outcomes keep an earlier failure, and recall, engine seams, cancellation and replays take their remaining forms", () =>
            {
                // The native status already failed the call, so a failed analysis or a failed child changes nothing.
                PSObject both = Native(runspace, "echo", "'-OnStdOut',{throw 'boom'}");
                Require(Text(both, "Outcome") == "Failed" && Dump(both).Contains("OutputCallbackFailed", StringComparison.Ordinal), "A failed call with a failed callback: " + Dump(both));
                DeliveryCmdletCases.Script(runspace, "param($command) $global:quietChild = $command", [StubCommand("echo")]);
                PSObject nested = Native(runspace, "echo", "'-OnComplete',{ $c = Read-QuietArguments -Arguments (@('-AsObject','-OnStdOut',{},'--') + $global:quietChild); $null = Invoke-QuietCall $c }");
                Require(Text(nested, "Outcome") == "Failed", "A failed call with a failed child: " + Dump(nested));
                // A successful native status is failed by a failed analysis, or takes the outcome of its first failed child.
                PSObject analysed = Native(runspace, "echo", "'-SuccessExitCodes',@(7),'-OnStdOut',{throw 'boom'}");
                Require(Text(analysed, "Outcome") == "Failed" && Dump(analysed).Contains("OutputCallbackFailed", StringComparison.Ordinal), "A successful call with a failed callback: " + Dump(analysed));
                PSObject parent = Native(runspace, "echo", "'-SuccessExitCodes',@(7),'-OnComplete',{ $c = Read-QuietArguments -Arguments (@('-AsObject','-OnStdOut',{},'--') + $global:quietChild); $null = Invoke-QuietCall $c }");
                Require(Text(parent, "Outcome") == "Failed", "A successful call with a failed child: " + Dump(parent));
                // SaveRecall alone records a direct call that has no callback and no handler.
                PSObject recorded = Native(runspace, "echo", "'-SaveRecall','-RecallRoot',$args[1],'-SuccessExitCodes',@(7)", Path.Combine(directory, "plain-recall"));
                Require(Text(recorded, "Outcome") == "Success" && DeliveryCmdletCases.Member(recorded, "Recall") is not null, "A callback-free recorded call: " + Dump(recorded));
                // A handler call without its own native status reports Unknown when a child timed out; a handler of another binary is skipped.
                string binary = Path.GetFileNameWithoutExtension(EngineCaseHost.FileName);
                DeliveryCmdletCases.Script(runspace, "param($command) $global:quietHang = $command; Register-QuietHandler 'probe-other' @{Binary='other-tool';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) 1}}; "
                    + "Register-QuietHandler 'probe-unknown' @{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) "
                    + "$c = Read-QuietArguments -Arguments (@('-AsObject','-TimeoutSeconds',1,'-OnStdOut',{},'--') + $global:quietHang); $null = Invoke-QuietCall $c; 'done'}}", [StubCommand("hang")]);
                try
                {
                    PSObject unknown = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true}", EngineCaseHost.FileName).Single();
                    string effect = Convert.ToString(Members.Get(Members.Get(unknown, "Execution"), "EffectStatus"), System.Globalization.CultureInfo.InvariantCulture) ?? "";
                    Require(effect == "Unknown" && Text(unknown, "Outcome") == "Timeout", "A handler with a timed-out child: " + effect + " " + Dump(unknown));
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-other; Unregister-QuietHandler probe-unknown"); }
                // Handler arguments without a registered handler never fall back to a direct call.
                PSObject orphan = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerArguments=@{V=1}}", EngineCaseHost.FileName).Single();
                Require(Text(orphan, "Outcome") == "Unsupported" && Dump(orphan).Contains("HandlerNotFound", StringComparison.Ordinal), "Orphan handler arguments: " + Dump(orphan));
                const string Plain = "$o = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-OnStdOut',{},'--') + $command); ";
                PSObject unsaved = DeliveryCmdletCases.Script(runspace, "param($command) " + Plain + "$o.SaveRecall = $false; Invoke-QuietCall $o", [StubCommand("echo")]).Single();
                Require(Text(unsaved, "Outcome") == "Success" && DeliveryCmdletCases.Member(unsaved, "Recall") is null, "SaveRecall false recorded: " + Dump(unsaved));
                // A seam reply may leave out an empty payload.
                PSObject seamed = DeliveryCmdletCases.Script(runspace, "param($command) & { function Send-QuietRequest { param($header, $payload) $r = [Quietly.EngineClient]::Send([Quietly.QuietSession]::Engine, $header, $payload, 30); "
                    + "if ($r.Payload.Length -eq 0) { [pscustomobject]@{ Header = $r.Header } } else { $r } }; " + Plain + "Invoke-QuietCall $o }", [StubCommand("echo")]).Single();
                Require(Text(seamed, "Outcome") == "Success", "A seam reply without a payload: " + Dump(seamed));
                // A token cancelled by the first output block stops the call while the remaining blocks drain.
                PSObject cancelled = DeliveryCmdletCases.Script(runspace, "param($command) $global:quietCts = [Threading.CancellationTokenSource]::new(); "
                    + "$o = Read-QuietArguments -Arguments (@('-AsObject','-InputText','x','-OnOutput',{ $global:quietCts.Cancel() },'--') + $command); $o.CancellationToken = $global:quietCts.Token; Invoke-QuietCall $o", [StubCommand("echo")]).Single();
                Require(Text(cancelled, "Outcome") == "Cancelled", "A call cancelled by its output: " + Dump(cancelled));
                // SaveRecall without a root records under the configured one, and the saved command line survives a replay.
                var configuration = QuietSession.Configuration ?? throw new Exception("The session configuration is not loaded");
                object? configuredRoot = configuration.Values["recall.root"];
                string configured = Path.Combine(directory, "configured-recall");
                try
                {
                    configuration.Values["recall.root"] = configured;
                    PSObject saved = Native(runspace, "echo", "'-SaveRecall','-SuccessExitCodes',@(7),'-OnStdOut',{}");
                    var capture = (RecallCapture)PSObject.AsPSObject(DeliveryCmdletCases.Member(saved, "Recall")!).BaseObject;
                    Require(capture.IsSaved && capture.ArgvString is { Length: > 0 } && Directory.GetDirectories(configured).Length == 1, "The configured recall root was not used: " + Dump(saved));
                    foreach (string input in new[] { "$c", "([pscustomobject]@{Recall=$c})", "$r" })
                    {
                        PSObject replayed = DeliveryCmdletCases.Script(runspace, "param($c, $r) Invoke-QuietRecall " + input + " -OnStdOut {}", capture, saved).Single();
                        Require(Text(replayed, "Outcome") == "Success", "A replay of " + input + ": " + Dump(replayed));
                    }
                    // A replay runs under the saved command line, not under the display of its own request.
                    object? replayedArgv = DeliveryCmdletCases.Script(runspace, "param($c) (Invoke-QuietRecall $c -OnComplete {param($r) $r.ArgvString}).Data", capture).Single().BaseObject;
                    Require(Equals(replayedArgv, capture.ArgvString), "A replay lost the saved command line: " + replayedArgv);
                    string chosen = Path.Combine(directory, "chosen-recall");
                    PSObject rooted = Native(runspace, "echo", "'-SaveRecall','-RecallRoot',$args[1],'-SuccessExitCodes',@(7),'-OnStdOut',{}", chosen);
                    Require(Text(rooted, "Outcome") == "Success" && Directory.GetDirectories(chosen).Length == 1 && Directory.GetDirectories(configured).Length == 1, "An explicit recall root was not used: " + Dump(rooted));
                }
                finally { configuration.Values["recall.root"] = configuredRoot; }
                return Task.CompletedTask;
            });

            await run("handler plans run the stub through Core, finish, clean up and refuse malformed plans", () =>
            {
                (string Factory, string Expected)[] plans =
                [
                    ("@{Arguments=$global:quietStub;Options=@{InputText='plan';SuccessExitCodes=@(7);OnStdOut={}};Finish={param($r) 'finished:' + $r.Outcome};Cleanup={$global:quietCleaned++}}", "Success|finished:Success"),
                    ("@{Arguments=$global:quietStub;Options=@{SuccessExitCodes=@(7);OnComplete={param($rt) 'arguments:' + $rt.HandlerArguments.Value}}}", "Success|arguments:9"),
                    ("@{Arguments=$global:quietStub;Options=@{SuccessExitCodes=@(7);OnComplete={param($rt) 1},{param($rt) $rt.Data + 1}}}", "Success|2"),
                    ("@{Arguments=$global:quietStub;Options=@{SuccessExitCodes=@(7);OnComplete=@()}}", "Failed|CallbackMustBeScriptBlock: OnComplete"),
                    ("@{Data=42}", "Success|42"),
                    ("$null", "Failed|QuietHandlerPlanRequired"),
                    ("'text'", "Failed|QuietHandlerPlanMustBeHashtable"),
                    ("@{Arguments=$global:quietStub;Options=@{OnStdOut={}};Finish='text';Cleanup='text'}", "Failed|CallbackMustBeScriptBlock: Finish"),
                    ("@{Arguments=$global:quietStub;Options='text'}", "Failed|QuietHandlerPlanRequiresArgumentsAndOptions"),
                    ("@{Options=@{OnStdOut={}}}", "Failed|QuietHandlerPlanRequiresArgumentsAndOptions"),
                    ("@{Arguments=$global:quietStub;Options=@{Nope=1}}", "Failed|InvalidQuietHandlerPlanOption: Nope"),
                    ("@{Arguments=$global:quietStub;Options=@{Output={}}}", "Failed|InvalidQuietHandlerPlanOption: Output"),
                    ("@{Arguments=$global:quietStub;Options=@{StdOut={}}}", "Failed|InvalidQuietHandlerPlanOption: StdOut"),
                    ("@{Arguments=$global:quietStub;Options=@{StdErr={}}}", "Failed|InvalidQuietHandlerPlanOption: StdErr"),
                    ("@{Arguments=$global:quietStub;Options=@{Complete={}}}", "Failed|InvalidQuietHandlerPlanOption: Complete"),
                ("@{Arguments=$global:quietStub;Options=@{StdoutMode='Bytes'}}", "Failed|InvalidQuietHandlerPlanOption: StdoutMode"),
                ("@{Arguments=$global:quietStub;Options=@{StderrMode='Bytes'}}", "Failed|InvalidQuietHandlerPlanOption: StderrMode"),
                    ("@{Arguments=$global:quietStub;Options=@{SuccessExitCodes=@(7)}}", "Failed|QuietHandlerPlanRequiresCallbacks"),
                ];
                foreach (var (factory, expected) in plans)
                {
                    DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-plan' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                        + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};CallbackFactory={param($rt) " + factory + "}}");
                    try
                    {
                        PSObject result = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-plan';HandlerArguments=@{Value=9}}", EngineCaseHost.FileName).Single();
                        string outcome = Text(result, "Outcome");
                        string actual = outcome + "|" + (outcome == "Success" ? Text(result, "Data") : Dump(result));
                        Require(outcome == expected.Split('|')[0] && actual.Contains(expected.Split('|')[1], StringComparison.Ordinal), factory + ": " + actual);
                    }
                    finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-plan"); }
                }
                Require(Convert.ToInt32(DeliveryCmdletCases.Script(runspace, "$global:quietCleaned").Single().BaseObject) == 1, "The plan cleanup did not run once");
                return Task.CompletedTask;
            });

            await run("a handler runs a companion command only while it is the current call", () =>
            {
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-companion' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                    + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) $global:quietRuntime = $rt; $rt.InvokeCompanionCommand(@{Arguments=$global:quietStub;Options=@{SuccessExitCodes=@(7);OnComplete={param($c) 'companion'}}}).Data}}");
                try
                {
                    PSObject result = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-companion'}", EngineCaseHost.FileName).Single();
                    Require(Text(result, "Outcome") == "Success" && Text(result, "Data") == "companion", "Companion: " + Dump(result));
                    DeliveryCmdletCases.Expect(runspace, "CompanionCommandUnavailable", "$global:quietRuntime.InvokeCompanionCommand(@{})");
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-companion; $global:quietRuntime = $null"); }
                return Task.CompletedTask;
            });

            await run("a log file runs a call nothing else reads, is appended to and released, and a bad destination stops the call before its tool starts", () =>
            {
                string log = Path.Combine(directory, "plain.log");
                PSObject alone = Native(runspace, "echo", "'-LogFile',$args[1],'-InputText','first','-SuccessExitCodes',@(7)", log);
                string first = File.ReadAllText(log);
                Require(Text(alone, "Outcome") == "Success" && first.Contains("\"Input\":\"first\"", StringComparison.Ordinal) && first.Contains("err", StringComparison.Ordinal), "A logged call without a callback: " + Dump(alone) + " " + first);
                // The log holds what the callbacks receive, in the same order, after what an earlier call left.
                Reset(runspace);
                PSObject again = Native(runspace, "echo", "'-LogFile',$args[1],'-InputText','second','-SuccessExitCodes',@(7),'-OnOutput',{param($e) [void]$global:quietNative.Add($e.Text)}", log);
                string both = File.ReadAllText(log);
                Require(Text(again, "Outcome") == "Success" && both.StartsWith(first, StringComparison.Ordinal) && both[first.Length..] == string.Concat(Collected(runspace)) && both.Contains("\"Input\":\"second\"", StringComparison.Ordinal),
                    "An appended log: " + Dump(again) + " " + both);
                using (new FileStream(log, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) { }
                // Handler arguments without a handler still never fall back to a direct call.
                PSObject orphan = DeliveryCmdletCases.Script(runspace, "param($path, $log) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerArguments=@{V=1};LogFile=$log}", EngineCaseHost.FileName, Path.Combine(directory, "orphan.log")).Single();
                Require(Text(orphan, "Outcome") == "Unsupported" && Dump(orphan).Contains("HandlerNotFound", StringComparison.Ordinal), "Orphan handler arguments with a log: " + Dump(orphan));

                void Refused(string code, string options, params object[] extra)
                {
                    Reset(runspace);
                    try { Native(runspace, "echo", options + ",'-SuccessExitCodes',@(7),'-OnComplete',{ [void]$global:quietNative.Add('ran') }", extra); }
                    catch (Exception error) when (ConfigurationService.Innermost(error).Message.StartsWith(code, StringComparison.Ordinal))
                    {
                        Require(Collected(runspace).Count == 0, code + " was reported after the call ran");
                        return;
                    }
                    throw new InvalidOperationException(options + " did not fail with " + code);
                }
                Refused("InvalidLogFile: name a file.", "'-LogFile',$args[1]", directory);
                Refused("LogFileParentMissing", "'-LogFile',$args[1]", Path.Combine(directory, "absent", "my.log"));
                using (new FileStream(log, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) Refused("LogFileWriteFailed: ", "'-LogFile',$args[1]", log);
                // A recall that cannot be created stops the call after its log was opened: the file is let go.
                string blocked = Path.Combine(directory, "blocked-root");
                File.WriteAllText(blocked, "a file where the recall root would be");
                string unused = Path.Combine(directory, "unused.log");
                string Blocked(string options)
                {
                    Reset(runspace);
                    try { Native(runspace, "echo", options + "'-SaveRecall','-RecallRoot',$args[1],'-OnComplete',{ [void]$global:quietNative.Add('ran') }", blocked, unused); }
                    catch (Exception error)
                    {
                        Require(Collected(runspace).Count == 0, "A call without its recall ran");
                        return error.Message;
                    }
                    throw new InvalidOperationException("A recall was created under a file");
                }
                string logged = Blocked("'-LogFile',$args[2],");
                using (new FileStream(unused, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) { }
                // The same failure reaches a caller that asked for no log.
                string plain = Blocked("");
                // Some hosts name the capture too, and each capture has an identity of its own: the messages share the root, not every character.
                foreach (string message in new[] { logged, plain }) Require(message.Contains(blocked, StringComparison.Ordinal), "The failure of the recall does not name its root: " + message);
                return Task.CompletedTask;
            });

            await run("a log that can no longer be written fails the call once, and the tool is still read to its end", () =>
            {
                RecordLog? opened = null;
                // The callback replaces the open log by one whose every append fails, as a full disk would.
                Action<QuietRuntime> fill = runtime => { opened ??= runtime.Log; runtime.Log = new RecordLog(new LogProbe { WriteError = new IOException("disk full"), FlushError = new IOException("disk full") }); };
                DeliveryCmdletCases.Script(runspace, "param($fill) $global:quietFill = $fill", fill);
                try
                {
                    Reset(runspace);
                    PSObject failed = Native(runspace, "echo", "'-LogFile',$args[1],'-InputText','x','-SuccessExitCodes',@(7),'-OnOutput',{param($e, $r) $global:quietFill.Invoke($r); [void]$global:quietNative.Add($e.Stream)}", Path.Combine(directory, "full.log"));
                    Require(Text(failed, "Outcome") == "Failed" && Text(failed, "ExitCode") == "7" && Phases(failed) == "LogFileWriteFailed/LogFile" && Dump(failed).Contains("LogFileWriteFailed:disk full", StringComparison.Ordinal),
                        "A log that filled up: " + Dump(failed) + " " + Phases(failed));
                    Require(Collected(runspace).Contains("stdout") && Collected(runspace).Contains("stderr"), "A failed log stopped the callbacks: " + string.Join("|", Collected(runspace)));
                }
                finally
                {
                    opened?.Dispose();
                    DeliveryCmdletCases.Script(runspace, "$global:quietFill = $null");
                }
                return Task.CompletedTask;
            });

            await run("a handler's business calls write to the caller's log; its other calls and a call nested in a callback do not", () =>
            {
                DeliveryCmdletCases.Script(runspace, "param($command) $global:quietChild = $command; Register-QuietHandler 'probe-log' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                    + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) foreach ($call in @(@('first','Business'),@('watched','Observation'),@('second','Business'))) { "
                    + "$null = $rt.InvokeCompanionCommand(@{Arguments=@($global:quietStub) + $call[0];Options=@{Role=$call[1];SuccessExitCodes=@(7);OnStdOut={param($e,$r) $r.Request.LogFile = 'named by a callback'}}}) }; 'served'}}", [StubCommand("echo")]);
                try
                {
                    string served = Path.Combine(directory, "handler.log");
                    PSObject result = DeliveryCmdletCases.Script(runspace, "param($path, $log) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-log';LogFile=$log}", EngineCaseHost.FileName, served).Single();
                    string text = File.ReadAllText(served);
                    // Its business calls name a file in their request once they run: they opened none, so they close none.
                    Require(Text(result, "Outcome") == "Success" && Text(result, "Data") == "served", "A handler-served call with a log: " + Dump(result));
                    Require(text.Contains("\"Arguments\":[\"first\"]", StringComparison.Ordinal) && text.Contains("\"Arguments\":[\"second\"]", StringComparison.Ordinal) && !text.Contains("\"Arguments\":[\"watched\"]", StringComparison.Ordinal),
                        "The log of a handler-served call: " + text);
                    Require(text.IndexOf("[\"first\"]", StringComparison.Ordinal) < text.IndexOf("[\"second\"]", StringComparison.Ordinal), "The business calls were logged out of order");
                    using (new FileStream(served, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) { }
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-log"); }
                // A call made from a callback is another call: it writes to no log but its own.
                string outer = Path.Combine(directory, "outer.log");
                PSObject nesting = Native(runspace, "echo", "'-LogFile',$args[1],'-InputText','outer','-SuccessExitCodes',@(7),'-OnComplete',{ "
                    + "$c = Read-QuietArguments -Arguments (@('-AsObject','-InputText','inner','-SuccessExitCodes',@(7),'-OnStdOut',{},'--') + $global:quietChild); $null = Invoke-QuietCall $c }", outer);
                string kept = File.ReadAllText(outer);
                Require(Text(nesting, "Outcome") == "Success" && kept.Contains("\"Input\":\"outer\"", StringComparison.Ordinal) && !kept.Contains("\"Input\":\"inner\"", StringComparison.Ordinal), "The log of a call with a nested call: " + Dump(nesting) + " " + kept);
                DeliveryCmdletCases.Script(runspace, "$global:quietChild = $null");
                return Task.CompletedTask;
            });

            await run("a redacted call shows a registered value nowhere: not in a record, the log, the command line or its report", () =>
            {
                Reset(runspace);
                string log = Path.Combine(directory, "redacted.log");
                PSObject result = Redacted(runspace, "'-Redact',{param($e,$r) [void]$global:quietNative.Add('R:' + $e.Stream); if ($e.Stream -eq 'command') { $r.Redact('s3cret','token') }},'-InputText','my s3cret',"
                    + "'-OnOutput',{param($e,$r) [void]$global:quietNative.Add($e.Stream + '=' + $e.Text)},'-OnComplete',{param($rt) $rt.ArgvString},'-LogFile',$args[1]", log);
                List<string> seen = Collected(runspace);
                string written = File.ReadAllText(log);
                // The command line first, then each stream as one line: the callback frames the output in lines.
                Require(Text(result, "Outcome") == "Success" && seen.Count == 5 && seen[0] == "R:command" && seen.Count(item => item == "R:stdout") == 1 && seen.Count(item => item == "R:stderr") == 1, "The events of a redacted call: " + Dump(result) + " " + string.Join("|", seen));
                Require(seen.Contains("stderr=err") && seen.Any(item => item.StartsWith("stdout={", StringComparison.Ordinal) && item.Contains("\"Input\":\"my [REDACTED:token]\"", StringComparison.Ordinal)
                    && item.Contains("\"Arguments\":[\"tok-[REDACTED:token]\"]", StringComparison.Ordinal)), "The records of a redacted call: " + string.Join("|", seen));
                Require(!string.Concat(seen).Contains("s3cret", StringComparison.Ordinal) && !written.Contains("s3cret", StringComparison.Ordinal) && written.Contains("tok-[REDACTED:token]", StringComparison.Ordinal), "A redacted value was shown: " + written);
                string line = Text(result, "Data");
                Require(line.EndsWith("tok-[REDACTED:token]", StringComparison.Ordinal) && !line.Contains("s3cret", StringComparison.Ordinal), "The command line of a redacted call: " + line);
                object report = DeliveryCmdletCases.Member(result, "Redaction")!;
                var labels = (IDictionary)DeliveryCmdletCases.Member(report, "Labels")!;
                Require(Text(report, "Records") == "3" && Text(report, "Replacements") == "2" && labels.Count == 1 && Convert.ToInt64(labels["token"]) == 2, "The report of a redacted call: " + Text(report, "Records") + " " + Text(report, "Replacements"));
                PSObject plain = Native(runspace, "echo", "'-SuccessExitCodes',@(7),'-OnStdOut',{}");
                Require(DeliveryCmdletCases.Member(plain, "Redaction") is null, "A call without -Redact reports a redaction");
                return Task.CompletedTask;
            });

            await run("a redaction callback that fails on the command line stops the call before its tool starts", () =>
            {
                Reset(runspace);
                PSObject stopped = Redacted(runspace, "'-Redact',{param($e,$r) throw \"no $($e.Text)\"},'-OnOutput',{param($e) [void]$global:quietNative.Add('ran')},'-OnComplete',{ [void]$global:quietNative.Add('ran') }");
                Require(Text(stopped, "Outcome") == "Failed" && Text(stopped, "ExitCode") == "" && Phases(stopped) == "RedactCallbackFailed/Redact" && !Dump(stopped).Contains("s3cret", StringComparison.Ordinal) && Collected(runspace).Count == 0,
                    "A call whose command event failed: " + Dump(stopped) + " " + string.Join("|", Collected(runspace)));
                Require(Text(DeliveryCmdletCases.Member(stopped, "Redaction"), "Records") == "1" && ((IDictionary)DeliveryCmdletCases.Member(stopped, "Completeness")!)["Analysis"] is false, "The report of a stopped call");
                return Task.CompletedTask;
            });

            await run("a redacted call captures only redacted output, in memory, on disk and in its ZIP, and no manifest holds its command line as the caller wrote it", async () =>
            {
                const string register = "'-Redact',{param($e,$r) if ($e.Stream -eq 'command') { $r.Redact('s3cret','token') }}";
                static RecallCapture Capture(object? value) => (RecallCapture)PSObject.AsPSObject(value!).BaseObject;
                static string Content(RecallCapture capture) => string.Concat(capture.Events.Select(item => System.Text.Encoding.UTF8.GetString(item.Bytes)));
                string root = Path.Combine(directory, "redacted-recall");
                DeliveryCmdletCases.Script(runspace, "param($root) $global:quietChild = $root", root);
                try
                {
                    Reset(runspace);
                    // While the call records, its manifest already says that the capture is redacted, and names no command line yet.
                    PSObject saved = Redacted(runspace, register + ",'-InputText','my s3cret','-Recall','-SaveRecall','-RecallRoot',$args[1],'-Zip','-OnStdOut',{},"
                        + "'-OnComplete',{ [void]$global:quietNative.Add([IO.File]::ReadAllText([IO.Directory]::GetFiles($global:quietChild, 'manifest.json', 'AllDirectories')[0])) }", root);
                    string recording = Collected(runspace).Single();
                    Require(recording.Contains("\"Redacted\":true", StringComparison.Ordinal) && recording.Contains("\"State\":\"Recording\"", StringComparison.Ordinal) && !recording.Contains("ArgvString", StringComparison.Ordinal)
                        && !recording.Contains("Redactions", StringComparison.Ordinal) && !recording.Contains("s3cret", StringComparison.Ordinal), "The manifest of a redacted call that still runs: " + recording);
                    RecallCapture disk = Capture(DeliveryCmdletCases.Member(saved, "Recall"));
                    Require(Text(saved, "Outcome") == "Success" && disk.IsSaved && disk.Redacted && disk.Redactions == 2 && disk.SourceComplete && disk.JournalMetadata!.Version == 5, "A saved redacted capture: " + Dump(saved) + " " + disk.Redactions);
                    Require(disk.ArgvString is { } line && line.EndsWith("tok-[REDACTED:token]", StringComparison.Ordinal) && !line.Contains("s3cret", StringComparison.Ordinal), "The command line of a redacted capture: " + disk.ArgvString);
                    Require(Content(disk).Contains("\"Input\":\"my [REDACTED:token]\"", StringComparison.Ordinal) && Content(disk).Contains("\"Arguments\":[\"tok-[REDACTED:token]\"]", StringComparison.Ordinal) && Content(disk).Contains("err", StringComparison.Ordinal),
                        "The events of a redacted capture: " + Content(disk));
                    Require(disk.MemoryCapture is { Redacted: true, Redactions: 2, SourceComplete: true } memory && memory.ArgvString == disk.ArgvString && Content(memory) == Content(disk), "The memory view of a saved redacted capture");
                    // Nothing the call wrote under its store holds the value: the manifest, the journal and, once read back, the ZIP.
                    string[] files = Directory.GetFiles(root, "*", SearchOption.AllDirectories);
                    Require(new[] { disk.RecallId + ".zip", "events.bin", "manifest.json" }.All(name => files.Any(file => Path.GetFileName(file) == name)), "The files of a redacted capture: " + string.Join(",", files.Select(Path.GetFileName)));
                    foreach (string file in files.Where(file => !file.EndsWith(".zip", StringComparison.Ordinal)))
                        Require(File.ReadAllBytes(file).AsSpan().IndexOf("s3cret"u8) < 0, "A redacted value was written to " + Path.GetFileName(file));
                    RecallCapture imported = await RecallArchive.ImportAsync(disk.StoragePath + ".zip", null, Path.Combine(directory, "redacted-import"));
                    Require(imported.Redacted && imported.Redactions == 2 && imported.ArgvString == disk.ArgvString && Content(imported) == Content(disk), "The ZIP of a redacted capture");

                    // A replay reads the redacted records the call handed on.
                    DeliveryCmdletCases.Script(runspace, "param($capture) $global:quietChild = $capture", disk);
                    string replayed = DeliveryCmdletCases.Script(runspace, "$r = Invoke-QuietRecall $global:quietChild -Data ([Collections.Generic.List[string]]::new()) -OnStdOut {param($e,$rt) $rt.Data.Add($e.Text)}; $r.Data -join '|'").Single().ToString();
                    Require(replayed.Contains("\"Arguments\":[\"tok-[REDACTED:token]\"]", StringComparison.Ordinal) && !replayed.Contains("s3cret", StringComparison.Ordinal) && !replayed.Contains('\n'), "The replay of a redacted capture: " + replayed);

                    // In memory alone the capture is redacted the same way; an analysis that fails leaves it short of its source, which was read whole.
                    RecallCapture kept = Capture(DeliveryCmdletCases.Member(Redacted(runspace, register + ",'-Recall','-OnStdOut',{}"), "Recall"));
                    Require(!kept.IsSaved && kept.Redacted && kept.Redactions == 1 && kept.SourceComplete && !Content(kept).Contains("s3cret", StringComparison.Ordinal) && Content(kept).Contains("tok-[REDACTED:token]", StringComparison.Ordinal),
                        "A redacted memory capture: " + Content(kept));
                    PSObject cut = Redacted(runspace, register + ",'-Recall','-OnStdOut',{param($e) throw 'stop'}");
                    RecallCapture partial = Capture(DeliveryCmdletCases.Member(cut, "Recall"));
                    Require(Text(cut, "Outcome") == "Failed" && partial.Redacted && !partial.SourceComplete && ((IDictionary)DeliveryCmdletCases.Member(cut, "Completeness")!)["Source"] is true, "The capture of a redacted call whose analysis failed: " + Dump(cut));

                    // Without a redaction a capture is raw output, and says nothing else.
                    RecallCapture raw = Capture(DeliveryCmdletCases.Member(Redacted(runspace, "'-Recall','-OnStdOut',{}"), "Recall"));
                    Require(!raw.Redacted && raw.Redactions is null && raw.SourceComplete && Content(raw).Contains("tok-s3cret", StringComparison.Ordinal) && raw.ArgvString!.EndsWith("tok-s3cret", StringComparison.Ordinal), "A raw capture: " + Content(raw));

                    // Its manifest names the command line from the start: a call that never ends still tells what it ran.
                    string open = Path.Combine(directory, "raw-recall");
                    DeliveryCmdletCases.Script(runspace, "param($root) $global:quietChild = $root", open);
                    Reset(runspace);
                    Redacted(runspace, "'-SaveRecall','-RecallRoot',$args[1],'-OnStdOut',{},'-OnComplete',{ [void]$global:quietNative.Add([IO.File]::ReadAllText([IO.Directory]::GetFiles($global:quietChild, 'manifest.json', 'AllDirectories')[0])) }", open);
                    using (var started = JsonDocument.Parse(Collected(runspace).Single()))
                        Require(started.RootElement.GetProperty("State").GetString() == "Recording" && started.RootElement.TryGetProperty("ArgvString", out JsonElement command) && command.GetString()!.EndsWith("tok-s3cret", StringComparison.Ordinal),
                            "The manifest of a raw call that still runs: " + started.RootElement);

                    // A call nested in a redacted one captures redacted output too, though it passes no -Redact of its own.
                    DeliveryCmdletCases.Script(runspace, "param($command) $global:quietChild = $command + 'tok-s3cret'", [StubCommand("echo")]);
                    PSObject nesting = Redacted(runspace, register + ",'-OnStdOut',{},'-OnComplete',{ $c = Read-QuietArguments -Arguments (@('-AsObject','-Recall','-SuccessExitCodes',@(7),'-OnStdOut',{},'--') + $global:quietChild); (Invoke-QuietCall $c).Recall }");
                    RecallCapture inner = Capture(DeliveryCmdletCases.Member(nesting, "Data"));
                    Require(Text(nesting, "Outcome") == "Success" && inner.Redacted && inner.Redactions == 1 && inner.SourceComplete && !Content(inner).Contains("s3cret", StringComparison.Ordinal)
                        && inner.ArgvString!.EndsWith("tok-[REDACTED:token]", StringComparison.Ordinal), "A capture nested in a redaction: " + Content(inner));
                }
                finally { DeliveryCmdletCases.Script(runspace, "$global:quietChild = $null"); }
            });

            await run("a call nested in a redacted call shows the values nowhere either, its own callback leaves with it and its diagnostics are masked", () =>
            {
                DeliveryCmdletCases.Script(runspace, "param($command) $global:quietChild = $command + 'tok-s3cret'", [StubCommand("echo")]);
                try
                {
                    Reset(runspace);
                    PSObject outer = Redacted(runspace, "'-Redact',{param($e,$r) [void]$global:quietNative.Add('outer'); if ($e.Stream -eq 'command') { $r.Redact('s3cret','token') }},'-OnStdOut',{},'-OnComplete',{ "
                        + "$first = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-Redact',{param($e,$r) [void]$global:quietNative.Add('inner')},"
                        + "'-OnOutput',{param($e,$r) [void]$global:quietNative.Add('child=' + $e.Text + '|' + $r.ArgvString)},'--') + $global:quietChild); "
                        + "$second = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-OnStdOut',{param($e) throw ('saw s3cret in ' + $e.Stream)},'--') + $global:quietChild); "
                        + "@{ First = Invoke-QuietCall $first; Second = Invoke-QuietCall $second } }");
                    var nested = (IDictionary)PSObject.AsPSObject(DeliveryCmdletCases.Member(outer, "Data")!).BaseObject;
                    object first = nested["First"]!, second = nested["Second"]!;
                    List<string> seen = Collected(runspace);
                    // The caller's callback reads its command line, its two lines, the two lines of the first nested call and the line on which the second one fails.
                    Require(seen.Count(item => item == "outer") == 6 && seen.Count(item => item == "inner") == 3, "The callbacks of a call tree ran " + seen.Count(item => item == "outer") + " and " + seen.Count(item => item == "inner") + " times");
                    List<string> children = seen.Where(item => item.StartsWith("child=", StringComparison.Ordinal)).ToList();
                    Require(children.Count == 2 && children.All(item => item.EndsWith("tok-[REDACTED:token]", StringComparison.Ordinal)) && children.Any(item => item.Contains("\"Arguments\":[\"tok-[REDACTED:token]\"]", StringComparison.Ordinal))
                        && !string.Concat(seen).Contains("s3cret", StringComparison.Ordinal), "The output of a nested call: " + string.Join("|", children));
                    Require(Text(first, "Outcome") == "Success" && Text(DeliveryCmdletCases.Member(first, "Redaction"), "Records") == "6" && DeliveryCmdletCases.Member(second, "Redaction") is null, "The reports of nested calls: " + Dump(first));
                    Require(Text(second, "Outcome") == "Failed" && Dump(second).Contains("OutputCallbackFailed:OnStdOut: saw [REDACTED:token] in stdout", StringComparison.Ordinal) && !Dump(second).Contains("s3cret", StringComparison.Ordinal), "The diagnostics of a nested call: " + Dump(second));
                    string execution = string.Join(";", Texts(DeliveryCmdletCases.Member(outer, "Execution")));
                    Require(Text(outer, "Outcome") == "Failed" && execution.Contains("saw [REDACTED:token] in stdout", StringComparison.Ordinal) && !execution.Contains("s3cret", StringComparison.Ordinal), "The issues of the caller: " + execution);
                    object report = DeliveryCmdletCases.Member(outer, "Redaction")!;
                    Require(Text(report, "Records") == "7" && Text(report, "Replacements") == "3", "The report of the caller: " + Text(report, "Records") + " " + Text(report, "Replacements"));
                }
                finally { DeliveryCmdletCases.Script(runspace, "$global:quietChild = $null"); }
                return Task.CompletedTask;
            });

            await run("a capture replayed inside a redacted call is masked like the output of a tool", () =>
            {
                PSObject captured = Redacted(runspace, "'-Recall','-OnStdOut',{}");
                DeliveryCmdletCases.Script(runspace, "param($capture) $global:quietChild = $capture", DeliveryCmdletCases.Member(captured, "Recall")!);
                try
                {
                    PSObject outer = Redacted(runspace, "'-Redact',{param($e,$r) if ($e.Stream -eq 'command') { $r.Redact('s3cret','token') }},'-OnStdOut',{},"
                        + "'-OnComplete',{ Invoke-QuietRecall $global:quietChild -OnStdOut {param($e) throw ('s3cret/' + $e.Text)} }");
                    object replay = DeliveryCmdletCases.Member(outer, "Data")!;
                    Require(Dump(replay).Contains("OutputCallbackFailed:OnStdOut: [REDACTED:token]/{", StringComparison.Ordinal) && Dump(replay).Contains("tok-[REDACTED:token]", StringComparison.Ordinal) && !Dump(replay).Contains("s3cret", StringComparison.Ordinal),
                        "A replay inside a redaction: " + Dump(replay));
                    // Outside a redaction the same capture still holds what the tool wrote.
                    string raw = DeliveryCmdletCases.Script(runspace, "$r = Invoke-QuietRecall $global:quietChild -Data ([Collections.Generic.List[string]]::new()) -OnStdOut {param($e,$rt) $rt.Data.Add($e.Text)}; -join $r.Data").Single().ToString();
                    Require(raw.Contains("tok-s3cret", StringComparison.Ordinal), "A capture taken outside a redaction: " + raw);
                }
                finally { DeliveryCmdletCases.Script(runspace, "$global:quietChild = $null"); }
                return Task.CompletedTask;
            });

            await run("a handler plan redacts with a callback of its own after the caller's, reads its command line masked, and a handler knows whether its call is redacted", () =>
            {
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-redact' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                    + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};CallbackFactory={param($rt) [void]$global:quietNative.Add('served:' + $rt.IsRedacted); "
                    + "@{Arguments=@($global:quietStub) + 'tok-s3cret';Options=@{SuccessExitCodes=@(7);InputText='user zq7kd';"
                    + "Redact={param($e,$r) [void]$global:quietNative.Add('plan:' + $e.Stream + ':' + $e.Text); if ($e.Text -match 'zq7kd') { $r.Redact('zq7kd','user') }};"
                    + "OnOutput={param($e,$r) [void]$global:quietNative.Add('out:' + $r.IsRedacted + ':' + $e.Stream + ':' + $e.Text)}}}}}");
                try
                {
                    Reset(runspace);
                    PSObject both = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-redact';"
                        + "Redact={param($e,$r) [void]$global:quietNative.Add('caller:' + $e.Stream + ':' + $e.Text); if ($e.Stream -eq 'command') { $r.Redact('s3cret','token') }}}", EngineCaseHost.FileName).Single();
                    List<string> seen = Collected(runspace);
                    string all = string.Join("|", seen);
                    Require(Text(both, "Outcome") == "Success" && seen[0].StartsWith("caller:command:", StringComparison.Ordinal) && seen.Contains("served:True") && !all.Contains("s3cret", StringComparison.Ordinal), "A redacted call served by a plan: " + Dump(both) + " " + all);
                    // The plan reads its command line as the caller's redaction left it.
                    string command = seen.Single(item => item.StartsWith("plan:command:", StringComparison.Ordinal));
                    Require(command.EndsWith("tok-[REDACTED:token]", StringComparison.Ordinal), "The command line a plan read: " + command);
                    // On a record the caller's callback reads first; the plan's reads what it left, and the handler what both left.
                    int caller = seen.FindIndex(item => item.StartsWith("caller:stdout:", StringComparison.Ordinal)), plan = seen.FindIndex(item => item.StartsWith("plan:stdout:", StringComparison.Ordinal));
                    Require(caller > 0 && plan > caller && seen[plan]["plan:".Length..] == seen[caller]["caller:".Length..] && seen[caller].Contains("\"Input\":\"user zq7kd\"", StringComparison.Ordinal)
                        && seen[caller].Contains("\"Arguments\":[\"tok-[REDACTED:token]\"]", StringComparison.Ordinal), "The order of the callbacks on a record: " + all);
                    string handed = seen.Single(item => item.StartsWith("out:True:stdout:", StringComparison.Ordinal));
                    Require(handed.Contains("\"Input\":\"user [REDACTED:user]\"", StringComparison.Ordinal) && handed.Contains("\"Arguments\":[\"tok-[REDACTED:token]\"]", StringComparison.Ordinal), "The record a redacting plan handed to its handler: " + handed);
                    // Two command lines and the two records of the business call were read; a token and a user were replaced.
                    object report = DeliveryCmdletCases.Member(both, "Redaction")!;
                    var labels = (IDictionary)DeliveryCmdletCases.Member(report, "Labels")!;
                    Require(Text(report, "Records") == "4" && Text(report, "Replacements") == "2" && Convert.ToInt64(labels["token"]) == 1 && Convert.ToInt64(labels["user"]) == 1, "The report of a call served by a redacting plan: " + Text(report, "Records") + " " + Text(report, "Replacements"));

                    // Without a redaction of the caller the plan redacts its own call only: the caller's call is not redacted and reports nothing.
                    Reset(runspace);
                    PSObject alone = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-redact'}", EngineCaseHost.FileName).Single();
                    seen = Collected(runspace);
                    handed = seen.SingleOrDefault(item => item.StartsWith("out:True:stdout:", StringComparison.Ordinal)) ?? "";
                    Require(Text(alone, "Outcome") == "Success" && seen[0] == "served:False" && seen.Single(item => item.StartsWith("plan:command:", StringComparison.Ordinal)).EndsWith("tok-s3cret", StringComparison.Ordinal)
                        && handed.Contains("\"Input\":\"user [REDACTED:user]\"", StringComparison.Ordinal) && handed.Contains("\"Arguments\":[\"tok-s3cret\"]", StringComparison.Ordinal)
                        && DeliveryCmdletCases.Member(alone, "Redaction") is null, "A plan that redacts alone: " + Dump(alone) + " " + string.Join("|", seen));
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-redact"); }
                return Task.CompletedTask;
            });

            await run("a handler and the calls it makes know that the caller lifted the output budgets, and a call nested in a callback does not", () =>
            {
                DeliveryCmdletCases.Script(runspace, "param($command) $global:quietChild = $command; Register-QuietHandler 'probe-budget' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                    + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};CallbackFactory={param($rt) [void]$global:quietNative.Add('served:' + $rt.NoBudget); "
                    + "@{Arguments=@($global:quietStub);Options=@{SuccessExitCodes=@(7);OnStdOut={param($e,$r) [void]$global:quietNative.Add('made:' + $r.NoBudget)}}}}}", [StubCommand("echo")]);
                try
                {
                    foreach (var (option, expected) in new[] { (";NoBudget=$true", "True"), ("", "False"), (";NoBudget=$false", "False") })
                    {
                        Reset(runspace);
                        PSObject served = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-budget'" + option + "}", EngineCaseHost.FileName).Single();
                        List<string> seen = Collected(runspace);
                        Require(Text(served, "Outcome") == "Success" && seen[0] == "served:" + expected && seen.Contains("made:" + expected) && !seen.Contains("made:" + (expected == "True" ? "False" : "True")),
                            "A handler under <" + option + ">: " + Dump(served) + " " + string.Join("|", seen));
                    }
                    // A call that a callback makes is another call, with a caller of its own: it lifts nothing unless it says so.
                    Reset(runspace);
                    PSObject direct = Native(runspace, "echo", "'-NoBudget','-SuccessExitCodes',@(7),'-OnStdOut',{param($e,$r) [void]$global:quietNative.Add('direct:' + $r.NoBudget)},"
                        + "'-OnComplete',{ $c = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-OnStdOut',{param($e,$r) [void]$global:quietNative.Add('nested:' + $r.NoBudget)},'--') + $global:quietChild); $null = Invoke-QuietCall $c }");
                    List<string> calls = Collected(runspace);
                    Require(Text(direct, "Outcome") == "Success" && calls.Contains("direct:True") && calls.Contains("nested:False") && !calls.Contains("nested:True"), "A call nested under lifted budgets: " + Dump(direct) + " " + string.Join("|", calls));
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-budget; $global:quietChild = $null"); }
                return Task.CompletedTask;
            });

            await run("an output handler is registered with the streams it reads and what selects it, listed in registration order and removed by name", () =>
            {
                try
                {
                    DeliveryCmdletCases.Script(runspace, "Register-QuietOutputHandler 'oh-a' -Binary tool -StdOut {} -Verbose:$false; "
                        + "Register-QuietOutputHandler -Handler 'oh-b' -Binary other -VersionRange '>=2' -TestVersion {param($v) $true} -Probe {'2'} -Match {param($q,$r) $true} -StdOut {} -StdErr {}; "
                        + "Register-QuietOutputHandler -Id 'oh-c' -Binary tool -TestVersion {param($v) $true} -ProbeFactory {} -StdErr {}");
                    List<PSObject> listed = DeliveryCmdletCases.Script(runspace, "Get-QuietOutputHandler").Where(view => Text(view, "Id").StartsWith("oh-", StringComparison.Ordinal)).ToList();
                    string Shown(PSObject view) => Text(view, "Id") + "/" + Text(view, "Binary") + "/" + (view.Properties["VersionRange"].Value ?? "null") + "/" + string.Join("+", (string[])view.Properties["Streams"].Value);
                    Require(string.Join("|", listed.Select(Shown)) == "oh-a/tool/null/StdOut|oh-b/other/>=2/StdOut+StdErr|oh-c/tool/null/StdErr", "Listed output handlers: " + string.Join("|", listed.Select(Shown)));
                    Require(listed.All(view => view.Properties.Count() == 4), "An output handler view shows more than its four fields");
                    Require(string.Join("|", DeliveryCmdletCases.Script(runspace, "Get-QuietOutputHandler tool").Select(view => Text(view, "Id"))) == "oh-a|oh-c", "Output handlers of one binary");
                    // Only what defines the handler is kept: a common parameter of the cmdlet is not part of it.
                    var kept = (Hashtable)OutputHandlerRegistry.Handlers["oh-a"]!;
                    Require(string.Join(",", kept.Keys.Cast<string>().Order(StringComparer.Ordinal)) == "Binary,Id,StdOut" && Equals(kept["Id"], "oh-a"), "A registered definition: " + string.Join(",", kept.Keys.Cast<string>().Order(StringComparer.Ordinal)));
                    Require(string.Join(",", ((Hashtable)OutputHandlerRegistry.Handlers["oh-b"]!).Keys.Cast<string>().Order(StringComparer.Ordinal)) == "Binary,Id,Match,Probe,StdErr,StdOut,TestVersion,VersionRange", "A full definition lost a field");

                    DeliveryCmdletCases.Expect(runspace, "OutputHandlerAlreadyRegistered: oh-a", "Register-QuietOutputHandler 'oh-a' -Binary tool -StdErr {}");
                    DeliveryCmdletCases.Expect(runspace, "MissingOutputHandlerField: StdOut or StdErr", "Register-QuietOutputHandler 'oh-none' -Binary tool");
                    DeliveryCmdletCases.Expect(runspace, "MissingOutputHandlerField: StdOut or StdErr", "Register-QuietOutputHandler 'oh-none' -Binary tool -StdOut $null -StdErr $null");
                    DeliveryCmdletCases.Expect(runspace, "MissingOutputHandlerField: Probe or ProbeFactory", "Register-QuietOutputHandler 'oh-none' -Binary tool -TestVersion {param($v) $true} -StdOut {}");
                    string refusal = DeliveryCmdletCases.Script(runspace, "try { Register-QuietOutputHandler 'oh-a' -Binary tool -StdErr {} } catch { $_.FullyQualifiedErrorId }").Single().ToString();
                    Require(refusal.StartsWith("OutputHandlerAlreadyRegistered,", StringComparison.Ordinal), "The error identity of a refused registration: " + refusal);
                    Require(!OutputHandlerRegistry.Handlers.Contains("oh-none") && Equals(((Hashtable)OutputHandlerRegistry.Handlers["oh-a"]!).ContainsKey("StdErr"), false), "A refused registration left something");

                    DeliveryCmdletCases.Script(runspace, "Unregister-QuietOutputHandler oh-b; Unregister-QuietOutputHandler -Id oh-missing");
                    Require(string.Join("|", DeliveryCmdletCases.Script(runspace, "Get-QuietOutputHandler").Select(view => Text(view, "Id")).Where(id => id.StartsWith("oh-", StringComparison.Ordinal))) == "oh-a|oh-c", "Output handlers after one left");
                }
                finally { DeliveryCmdletCases.Script(runspace, "'oh-a','oh-b','oh-c','oh-none' | ForEach-Object { Unregister-QuietOutputHandler $_ }"); }
                return Task.CompletedTask;
            });

            await run("a call runs the output handlers of its binary that match it, in registration order, also on the calls a handler makes, and leaves an unframed stream as written", () =>
            {
                string binary = Path.GetFileNameWithoutExtension(EngineCaseHost.FileName);
                const string Read = "'-OnStdOut',{param($e,$r) [void]$global:quietNative.Add('out:' + $e.Text)},'-OnStdErr',{param($e,$r) [void]$global:quietNative.Add('err:' + $e.Text)}";
                DeliveryCmdletCases.Script(runspace, "$global:quietMatch = $true; "
                    + "Register-QuietOutputHandler 'oh-up' -Binary '" + binary + "' -Match {param($request,$runtime) [void]$global:quietNative.Add('match:' + ($request.ArgumentList -contains 'tok-s3cret') + ':' + $runtime.IsRedacted); $global:quietMatch} "
                    + "-StdOut {param($e,$r) $e.Text.Replace('tok-','TOK-')} -StdErr {param($e,$r) 'E:' + $e.Text}; "
                    + "Register-QuietOutputHandler 'oh-other' -Binary 'no-such-tool' -StdOut {param($e,$r) 'never'} -StdErr {param($e,$r) 'never'}; "
                    + "Register-QuietOutputHandler 'oh-tail' -Binary '" + binary + "' -StdOut {param($e,$r) $e.Text + '|' + ($r.OutputHandlers -join ',')}; "
                    + "Register-QuietHandler 'oh-served' @{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};CallbackFactory={param($rt) [void]$global:quietNative.Add('served:' + ($rt.OutputHandlers -join ',')); "
                    + "@{Arguments=@($global:quietStub) + 'tok-s3cret';Options=@{SuccessExitCodes=@(7);RecordDelimiter='LF';OnStdOut={param($e,$r) [void]$global:quietNative.Add('inner:' + $e.Text)}}}}}");
                try
                {
                    // A direct call: both handlers of the binary, in the order they were registered, and the one of another binary never.
                    // Selecting them leaves the call without a companion runner, as a direct call has none.
                    Reset(runspace);
                    PSObject matched = Redacted(runspace, "'-RecordDelimiter','LF'," + Read + ",'-OnComplete',{param($r) try { $null = $r.InvokeCompanionCommand(@{}) } catch { [void]$global:quietNative.Add('runner:' + $_.Exception.Message.Contains('CompanionCommandUnavailable')) }}");
                    List<string> seen = Collected(runspace);
                    Require(Text(matched, "Outcome") == "Success" && seen.Count(item => item.StartsWith("match:", StringComparison.Ordinal)) == 1 && seen.Contains("match:True:False")
                        && seen.Count(item => item.StartsWith("out:", StringComparison.Ordinal)) == 1 && seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal) && item.Contains("TOK-s3cret") && item.EndsWith("|oh-up,oh-tail", StringComparison.Ordinal))
                        && seen.Contains("err:E:err") && seen.Contains("runner:True"), "A call through its output handlers: " + Dump(matched) + " " + string.Join("#", seen));

                    // A handler whose Match refuses the call is not part of it.
                    Reset(runspace);
                    DeliveryCmdletCases.Script(runspace, "$global:quietMatch = $false");
                    PSObject skipped = Redacted(runspace, "'-RecordDelimiter','LF'," + Read);
                    seen = Collected(runspace);
                    Require(Text(skipped, "Outcome") == "Success" && seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal) && item.Contains("tok-s3cret") && item.EndsWith("|oh-tail", StringComparison.Ordinal)) && seen.Contains("err:err"),
                        "A call that a handler does not match: " + string.Join("#", seen));

                    // A Match that answers anything but one Boolean stops the call before its tool starts.
                    Reset(runspace);
                    DeliveryCmdletCases.Script(runspace, "$global:quietMatch = 'yes'");
                    PSObject refused = Redacted(runspace, "'-RecordDelimiter','LF'," + Read);
                    seen = Collected(runspace);
                    Require(Text(refused, "Outcome") == "Failed" && Dump(refused).Contains("OutputHandlerMatchMustReturnOneBoolean") && !seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal) || item.StartsWith("err:", StringComparison.Ordinal)),
                        "A Match that answers a text: " + Dump(refused) + " " + string.Join("#", seen));

                    // Without framing, and with neither -OnStdOut nor -OnStdErr, there is no record: the handlers are selected and read nothing.
                    Reset(runspace);
                    DeliveryCmdletCases.Script(runspace, "$global:quietMatch = $true");
                    PSObject unframed = Redacted(runspace, "'-OnOutput',{param($e,$r) [void]$global:quietNative.Add($e.Stream.Substring(3) + ':' + $e.Text)}");
                    seen = Collected(runspace);
                    string whole = string.Concat(seen.Where(item => item.StartsWith("out:", StringComparison.Ordinal)).Select(item => item[4..]));
                    Require(Text(unframed, "Outcome") == "Success" && whole.Contains("tok-s3cret") && !whole.Contains("|oh-") && seen.Contains("match:True:False")
                        && string.Concat(seen.Where(item => item.StartsWith("err:", StringComparison.Ordinal)).Select(item => item[4..])) == "err", "An unframed call: " + string.Join("#", seen));

                    // The second call of one script runs its output handlers like the first.
                    Reset(runspace);
                    DeliveryCmdletCases.Script(runspace, "foreach ($i in 1, 2) { $o = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-RecordDelimiter','LF','-OnStdOut',{param($e,$r) [void]$global:quietNative.Add($e.Text)},'--') + $args[0] + 'tok-s3cret'); $null = Invoke-QuietCall $o }",
                        [StubCommand("echo")]);
                    seen = Collected(runspace).Where(item => item.EndsWith("|oh-up,oh-tail", StringComparison.Ordinal)).ToList();
                    Require(seen.Count == 2 && seen.All(item => item.Contains("TOK-s3cret")), "Two calls of one script: " + string.Join("#", Collected(runspace)));

                    // A handler-served call runs no tool itself: the call its handler makes is the one the output handlers read.
                    Reset(runspace);
                    PSObject served = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='oh-served'}", EngineCaseHost.FileName).Single();
                    seen = Collected(runspace);
                    Require(Text(served, "Outcome") == "Success" && seen.Contains("served:") && seen.Count(item => item.StartsWith("match:", StringComparison.Ordinal)) == 1
                        && seen.Any(item => item.StartsWith("inner:", StringComparison.Ordinal) && item.Contains("TOK-s3cret") && item.EndsWith("|oh-up,oh-tail", StringComparison.Ordinal)), "A call made by a handler: " + Dump(served) + " " + string.Join("#", seen));

                    // Once removed, a handler reads nothing.
                    Reset(runspace);
                    DeliveryCmdletCases.Script(runspace, "Unregister-QuietOutputHandler oh-up; Unregister-QuietOutputHandler oh-tail");
                    Redacted(runspace, "'-RecordDelimiter','LF'," + Read);
                    seen = Collected(runspace);
                    Require(seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal) && item.Contains("tok-s3cret") && !item.Contains("|oh-")) && seen.Contains("err:err") && !seen.Any(item => item.StartsWith("match:", StringComparison.Ordinal)),
                        "A call after its output handlers left: " + string.Join("#", seen));
                }
                finally
                {
                    DeliveryCmdletCases.Script(runspace, "'oh-up','oh-other','oh-tail' | ForEach-Object { Unregister-QuietOutputHandler $_ }; Unregister-QuietHandler oh-served; $global:quietMatch = $null");
                }
                return Task.CompletedTask;
            });

            await run("an output handler bound to a version probes once per binary, reads only the versions it accepts, and its probe is read as the tool wrote it", () =>
            {
                // The versions kept by an earlier run of this case would spare the probes it counts.
                HandlerRegistry.ProbeCache.Clear();
                string binary = Path.GetFileNameWithoutExtension(EngineCaseHost.FileName);
                const string Read = "'-RecordDelimiter','LF','-OnStdOut',{param($e,$r) [void]$global:quietNative.Add('out:' + $e.Text)},'-OnStdErr',{param($e,$r) [void]$global:quietNative.Add('err:' + $e.Text)}";
                DeliveryCmdletCases.Script(runspace, "$global:quietProbes = 0; $global:quietWanted = '2'; "
                    // Registered first: it would rewrite the probe of the next one if a probe went through the output handlers.
                    + "Register-QuietOutputHandler 'oh-all' -Binary '" + binary + "' -StdOut {param($e,$r) $e.Text.Replace('ver-','VER-')}; "
                    + "Register-QuietOutputHandler 'oh-v2' -Binary '" + binary + "' -VersionRange '2.x' -ProbeFactory {param($rt) $global:quietProbes++; if ($global:quietProbes -gt 2) { throw 'a probe probed again' }; "
                    + "@{Arguments=@($global:quietStub) + 'ver-2';Options=@{Role='Probe';SuccessExitCodes=@(7);RecordDelimiter='LF';Data=@{};OnStdOut={param($e,$r) $r.Data.Text = $e.Text};"
                    + "OnComplete={param($r) [void]$global:quietNative.Add('probe:' + $r.Data.Text.Contains('ver-2') + ':' + ($r.OutputHandlers -join ',')); if ($r.Data.Text -match 'ver-(\\d)') { $Matches[1] } else { 'none' }}}}} "
                    + "-TestVersion {param($v) [void]$global:quietNative.Add('test:' + $v); $v -eq $global:quietWanted} -StdOut {param($e,$r) $e.Text.Replace('tok-','V2-')}");
                string Children(PSObject result) => DeliveryCmdletCases.Script(runspace, "param($r) $r.Execution.Children", result).Single().ToString();
                string Probes() => DeliveryCmdletCases.Script(runspace, "$global:quietProbes").Single().ToString();
                try
                {
                    // The first call probes, as a call of its own; the second reads the kept version.
                    Reset(runspace);
                    PSObject first = Redacted(runspace, Read);
                    List<string> seen = Collected(runspace);
                    Require(Text(first, "Outcome") == "Success" && seen.Contains("probe:True:") && seen.Contains("test:2") && seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal) && item.Contains("V2-s3cret")),
                        "A call that probes for its output handler: " + Dump(first) + " " + string.Join("#", seen));
                    Require(Children(first) == "1" && Probes() == "1", "The probe of an output handler is not one call of the call that needed it");
                    Reset(runspace);
                    PSObject second = Redacted(runspace, Read);
                    seen = Collected(runspace);
                    Require(seen.Contains("test:2") && !seen.Any(item => item.StartsWith("probe:", StringComparison.Ordinal)) && seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal) && item.Contains("V2-s3cret"))
                        && Children(second) == "0" && Probes() == "1", "A second call probed again: " + string.Join("#", seen));

                    // A version the handler refuses: the call goes on without it.
                    Reset(runspace);
                    DeliveryCmdletCases.Script(runspace, "$global:quietWanted = '3'");
                    Redacted(runspace, Read);
                    seen = Collected(runspace);
                    Require(seen.Contains("test:2") && seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal) && item.Contains("tok-s3cret")) && Probes() == "1", "A refused version: " + string.Join("#", seen));
                    DeliveryCmdletCases.Script(runspace, "$global:quietWanted = '2'");

                    // A handler of the same name keeps a version of its own: the two probes need not agree.
                    DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'oh-v2' @{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $v -eq '9'};Probe={'9'};"
                        + "CallbackFactory={param($rt) @{Arguments=@($global:quietStub) + 'tok-s3cret';Options=@{SuccessExitCodes=@(7);RecordDelimiter='LF';OnStdOut={param($e,$r) [void]$global:quietNative.Add('inner:' + $e.Text)}}}}}");
                    Reset(runspace);
                    PSObject served = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='oh-v2'}", EngineCaseHost.FileName).Single();
                    seen = Collected(runspace);
                    Require(Text(served, "Outcome") == "Success" && seen.Any(item => item.StartsWith("inner:", StringComparison.Ordinal) && item.Contains("V2-s3cret")), "A handler and an output handler of one name: " + Dump(served) + " " + string.Join("#", seen));

                    // A Probe block answers the version itself, once; a TestVersion that answers no Boolean stops the call.
                    DeliveryCmdletCases.Script(runspace, "Register-QuietOutputHandler 'oh-p' -Binary '" + binary + "' -Probe {param($rt) [void]$global:quietNative.Add('block:' + ($rt -is [Quietly.Cmdlets.QuietRuntime])); '2'} -TestVersion {param($v) $v -eq '2'} -StdErr {param($e,$r) 'P:' + $e.Text}");
                    Reset(runspace);
                    Redacted(runspace, Read);
                    Redacted(runspace, Read);
                    seen = Collected(runspace);
                    Require(seen.Count(item => item == "block:True") == 1 && seen.Count(item => item == "err:P:err") == 2, "A Probe block: " + string.Join("#", seen));
                    DeliveryCmdletCases.Script(runspace, "Register-QuietOutputHandler 'oh-odd' -Binary '" + binary + "' -Probe {'2'} -TestVersion {param($v) 'yes'} -StdOut {}");
                    Reset(runspace);
                    PSObject odd = Redacted(runspace, Read);
                    seen = Collected(runspace);
                    Require(Text(odd, "Outcome") == "Failed" && Dump(odd).Contains("VersionPredicateMustReturnOneBoolean") && !seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal)), "A TestVersion that answers a text: " + Dump(odd));
                    DeliveryCmdletCases.Script(runspace, "Unregister-QuietOutputHandler oh-odd");

                    // A probe that fails stops the call before its tool starts, and names the handler.
                    DeliveryCmdletCases.Script(runspace, "Register-QuietOutputHandler 'oh-bad' -Binary '" + binary + "' -ProbeFactory {param($rt) @{Arguments=@($global:quietStub);Options=@{OnComplete={param($r) '1'}}}} -TestVersion {param($v) $true} -StdOut {}");
                    Reset(runspace);
                    PSObject bad = Redacted(runspace, Read);
                    seen = Collected(runspace);
                    Require(Text(bad, "Outcome") == "Failed" && Dump(bad).Contains("VersionProbeFailed: oh-bad") && !seen.Any(item => item.StartsWith("out:", StringComparison.Ordinal)), "A failed probe of an output handler: " + Dump(bad));
                }
                finally
                {
                    DeliveryCmdletCases.Script(runspace, "'oh-all','oh-v2','oh-p','oh-odd','oh-bad' | ForEach-Object { Unregister-QuietOutputHandler $_ }; Unregister-QuietHandler oh-v2; $global:quietProbes = $null; $global:quietWanted = $null");
                    HandlerRegistry.ProbeCache.Clear();
                }
                return Task.CompletedTask;
            });

            await run("a version that a redaction masked serves its call only, a kept version is masked the same way, and a redacted call keeps a version it left whole", () =>
            {
                // The versions kept by an earlier run of this case would spare the probes it counts.
                HandlerRegistry.ProbeCache.Clear();
                DeliveryCmdletCases.Script(runspace, "$global:quietProbes = 0");
                foreach (string id in new[] { "probe-masked", "probe-whole" })
                    DeliveryCmdletCases.Script(runspace, "Register-QuietHandler '" + id + "' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                        + "';VersionRange='*';TestVersion={param($v) [void]$global:quietNative.Add('version=' + $v); $true};ProbeFactory={param($rt) $global:quietProbes++; "
                        + "@{Arguments=@($global:quietStub) + 'qv=9z4k';Options=@{Role='Probe';SuccessExitCodes=@(7);RecordDelimiter='LF';Data=@{};"
                        + "OnStdOut={param($e,$c) if ($e.Text -match 'qv=([^\"]+)') { $c.Data.V = $Matches[1] }};OnComplete={param($c) $c.Data.V}}}};Execute={param($rt) 'served'}}");
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-object' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                    + "';VersionRange='*';TestVersion={param($v) [void]$global:quietNative.Add('version=' + $v.GetType().Name + ':' + $v); $true};Probe={[version]'2.0'};Execute={param($rt) 'served'}}");
                (PSObject Result, string Versions, int Probes) Call(string id, string value)
                {
                    Reset(runspace);
                    string redact = value.Length == 0 ? "" : ";Redact={param($e,$r) if ($e.Stream -eq 'command') { $r.Redact('" + value + "','v') }}";
                    PSObject result = DeliveryCmdletCases.Script(runspace, "param($path, $id) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId=$id" + redact + "}", EngineCaseHost.FileName, id).Single();
                    Require(Text(result, "Outcome") == "Success" && Text(result, "Data") == "served", id + " with <" + value + ">: " + Dump(result));
                    return (result, string.Join("|", Collected(runspace)), Convert.ToInt32(DeliveryCmdletCases.Script(runspace, "$global:quietProbes").Single().BaseObject));
                }
                try
                {
                    // The probe prints the value the caller redacts: the handler reads a masked version, which is not kept.
                    var masked = Call("probe-masked", "9z4k");
                    Require(masked.Versions == "version=[REDACTED:v]" && masked.Probes == 1 && Text(DeliveryCmdletCases.Member(masked.Result, "Redaction"), "Replacements") == "1", "A masked version: " + masked.Versions + " after " + masked.Probes);
                    // The next call probes again, reads what the tool says and keeps it.
                    var plain = Call("probe-masked", "");
                    Require(plain.Versions == "version=9z4k" && plain.Probes == 2, "A version probed after a masked one: " + plain.Versions + " after " + plain.Probes);
                    var kept = Call("probe-masked", "");
                    Require(kept.Versions == "version=9z4k" && kept.Probes == 2, "A kept version: " + kept.Versions + " after " + kept.Probes);
                    // A redacted call that uses the kept version reads it masked too, and counts no replacement for it: nothing was output.
                    var again = Call("probe-masked", "9z4k");
                    Require(again.Versions == "version=[REDACTED:v]" && again.Probes == 2 && Text(DeliveryCmdletCases.Member(again.Result, "Redaction"), "Replacements") == "0", "A kept version under a redaction: " + again.Versions + " after " + again.Probes);
                    Require(Call("probe-masked", "").Versions == "version=9z4k", "A redacted call changed the kept version");
                    // A redaction that masks nothing in the probe keeps its version like any call.
                    var whole = Call("probe-whole", "zz-absent-9");
                    var reused = Call("probe-whole", "");
                    Require(whole.Versions == "version=9z4k" && whole.Probes == 3 && reused.Versions == "version=9z4k" && reused.Probes == 3, "A version probed whole under a redaction: " + whole.Probes + " then " + reused.Probes);
                    // Only a text is masked: a version of another type reaches the handler as the probe returned it.
                    Require(Call("probe-object", "2.0").Versions == "version=Version:2.0", "A version that is no text under a redaction");
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-masked; Unregister-QuietHandler probe-whole; Unregister-QuietHandler probe-object; $global:quietProbes = $null"); }
                return Task.CompletedTask;
            });

            await run("version probes run through a factory and refuse a malformed, failing or silent probe", () =>
            {
                (string Factory, string Expected)[] probes =
                [
                    ("@{Arguments=$global:quietStub;Options=@{SuccessExitCodes=@(7);OnComplete={param($c) '1.0'}}}", "Success"),
                    ("'text'", "VersionProbeFactoryMustReturnCommand"),
                    ("@{Arguments=$global:quietStub;Options=@{OnComplete={param($c) '1.0'}}}", "VersionProbeFailed: probe-factory-2"),
                    ("@{Arguments=$global:quietStub;Options=@{SuccessExitCodes=@(7);OnComplete={}}}", "VersionProbeMustReturnOneValue"),
                    ("", "VersionProbeFactoryMustReturnCommand"),
                ];
                for (int index = 0; index < probes.Length; index++)
                {
                    // A distinct identity per row keeps the per-handler probe cache out of the comparison.
                    string id = "probe-factory-" + index;
                    DeliveryCmdletCases.Script(runspace, "Register-QuietHandler '" + id + "' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                        + "';VersionRange='*';TestVersion={param($v) $v -eq '1.0'};ProbeFactory={param($rt) " + probes[index].Factory + "};Execute={param($rt) 'probed'}}");
                    try
                    {
                        PSObject result = DeliveryCmdletCases.Script(runspace, "param($path, $id) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId=$id}", EngineCaseHost.FileName, id).Single();
                        string actual = Text(result, "Outcome") == "Success" ? "Success" : Dump(result);
                        Require(probes[index].Expected == "Success" ? actual == "Success" && Text(result, "Data") == "probed" : actual.Contains(probes[index].Expected, StringComparison.Ordinal), id + ": " + actual);
                    }
                    finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler '" + id + "'"); }
                }
                return Task.CompletedTask;
            });

            await run("an enabled telemetry saves the invocation with its phases, and a failing seam reports StorageUnavailable", () =>
            {
                CaseSetup.Settings["telemetry.enabled"] = true;
                try
                {
                    PSObject measured = Native(runspace, "echo", "'-MeasurePhases','-SuccessExitCodes',@(7),'-OnStdOut',{}");
                    var phases = (Hashtable)PSObject.AsPSObject(DeliveryCmdletCases.Member(DeliveryCmdletCases.Member(measured, "Measurement")!, "Phases")!).BaseObject;
                    Require(phases["SaveRoundTripMs"] is double && phases["MetadataProjectionMs"] is double && phases["Storage"] is not null, "The phases lost the save");
                    PSObject plain = Native(runspace, "echo", "'-SuccessExitCodes',@(7),'-OnStdOut',{}");
                    Require(Text(DeliveryCmdletCases.Member(plain, "Measurement"), "Status") == "CountersOnly", "A plain save changed the status");
                    PSObject seamed = DeliveryCmdletCases.Script(runspace, "param($path) & { function Send-QuietRequest { param($header, $payload) if ($header.Action -eq 'save') { throw 'seam down' } }; "
                        + "Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;Data=1} }", EngineCaseHost.FileName).Single();
                    PSObject measurement = PSObject.AsPSObject(DeliveryCmdletCases.Member(seamed, "Measurement")!);
                    Require(Text(measurement, "Status") == "StorageUnavailable" && Text(measurement, "StorageError") == "seam down", "Seam: " + Text(measurement, "StorageError"));
                }
                finally { CaseSetup.Settings["telemetry.enabled"] = false; }
                PSObject empty = DeliveryCmdletCases.Script(runspace, "param($command) & { function Send-QuietRequest { param($header, $payload) }; "
                    + "$o = Read-QuietArguments -Arguments (@('-AsObject','-OnStdOut',{},'--') + $command); Invoke-QuietCall $o }",
                    [StubCommand("echo")]).Single();
                Require(Text(empty, "Outcome") == "Failed" && Dump(empty).Contains("EmptyEngineReply", StringComparison.Ordinal), "An empty seam reply was accepted: " + Dump(empty));
                return Task.CompletedTask;
            });

            await run("an enabled telemetry saves a delivery once per store and reports an unusable database as StorageUnavailable", () =>
            {
                CaseSetup.Settings["telemetry.enabled"] = true;
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-telemetry' @{Binary='" + Path.GetFileNameWithoutExtension(EngineCaseHost.FileName)
                    + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) 42}}");
                try
                {
                    const string Call = "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-telemetry'}";
                    PSObject healthy = DeliveryCmdletCases.Script(runspace, Call, EngineCaseHost.FileName).Single();
                    string first = (string)DeliveryCmdletCases.Script(runspace, "param($r) Out-QuietResult $r", healthy).Single().BaseObject;
                    string again = (string)DeliveryCmdletCases.Script(runspace, "param($r) Out-QuietResult $r", healthy).Single().BaseObject;
                    Require(first == again && Text(DeliveryCmdletCases.Member(healthy, "Measurement"), "StorageError") == "", "A healthy delivery save failed: " + Text(DeliveryCmdletCases.Member(healthy, "Measurement"), "StorageError"));
                    // A .NET failure inside the seam reports its own message, not PowerShell's wrapper.
                    PSObject wrapped = DeliveryCmdletCases.Script(runspace, Call, EngineCaseHost.FileName).Single();
                    DeliveryCmdletCases.Script(runspace, "param($r) & { function Send-QuietRequest { param($header) [void][int]::Parse('x') }; $null = Out-QuietResult $r }", wrapped);
                    string inner = Text(DeliveryCmdletCases.Member(wrapped, "Measurement"), "StorageError");
                    Require(Text(DeliveryCmdletCases.Member(wrapped, "Measurement"), "Status") == "StorageUnavailable" && inner.Length > 0 && !inner.Contains("Exception calling", StringComparison.Ordinal),
                        "A wrapped seam failure: " + inner);
                    // A directory is no SQLite database: the restarted engine cannot store anything.
                    EngineLifecycle.Stop(30);
                    CaseSetup.Settings["telemetry.database"] = directory;
                    PSObject broken = DeliveryCmdletCases.Script(runspace, Call, EngineCaseHost.FileName).Single();
                    Require(Text(broken, "Outcome") == "Success" && Text(DeliveryCmdletCases.Member(broken, "Measurement"), "Status") == "StorageUnavailable", "An unusable database saved the invocation");
                    DeliveryCmdletCases.Script(runspace, "param($r) $null = Out-QuietResult $r", broken);
                    Require(Text(DeliveryCmdletCases.Member(broken, "Measurement"), "Status") == "StorageUnavailable" && Text(DeliveryCmdletCases.Member(broken, "Measurement"), "StorageError").Length > 0,
                        "An unusable database saved the delivery");
                }
                finally
                {
                    CaseSetup.Settings["telemetry.enabled"] = false;
                    CaseSetup.Settings["telemetry.database"] = Path.Combine(directory, "gains.sqlite");
                    try { EngineLifecycle.Stop(1); } catch (Exception) { QuietSession.Engine = null; }
                    DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-telemetry");
                }
                return Task.CompletedTask;
            });
        }
        finally
        {
            try { EngineLifecycle.Stop(1); } catch (Exception) { QuietSession.Engine = null; }
            if (setup.Done) CaseSetup.Settings["telemetry.database"] = database;
            DeliveryCmdletCases.Script(runspace, "$global:quietNative = $null; $global:quietStub = $null; $global:quietCleaned = $null");
            try { Directory.Delete(directory, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>Clears the collected callback lines.</summary>
    private static void Reset(Runspace runspace) => DeliveryCmdletCases.Script(runspace, "$global:quietNative = [Collections.Generic.List[string]]::new()");

    /// <summary>Lines the callbacks collected.</summary>
    private static List<string> Collected(Runspace runspace) => DeliveryCmdletCases.Script(runspace, "$global:quietNative").Select(item => item.ToString()).ToList();

    /// <summary>Parses the echo child's report from the collected stdout text.</summary>
    private static (string Input, string[] Arguments) Echo(Runspace runspace)
    {
        string text = string.Concat(Collected(runspace).Where(item => item.StartsWith("stdout=", StringComparison.Ordinal)).Select(item => item["stdout=".Length..]));
        using var document = JsonDocument.Parse(text);
        return (document.RootElement.GetProperty("Input").GetString()!, document.RootElement.GetProperty("Arguments").EnumerateArray().Select(item => item.GetString()!).ToArray());
    }

    /// <summary>A Spectre console that writes to a buffer, live or plain, wide enough to keep a dashboard heading on one line.</summary>
    /// <param name="buffer">Receives everything the dashboard draws.</param>
    /// <param name="interactive">True for a live console, false for a redirected one.</param>
    private static Spectre.Console.IAnsiConsole UiConsole(StringWriter buffer, bool interactive)
    {
        var created = Spectre.Console.AnsiConsole.Create(new Spectre.Console.AnsiConsoleSettings
        {
            Ansi = Spectre.Console.AnsiSupport.Yes,
            Interactive = interactive ? Spectre.Console.InteractionSupport.Yes : Spectre.Console.InteractionSupport.No,
            Out = new Spectre.Console.AnsiConsoleOutput(buffer),
            // Default enrichers turn a CI host (GITHUB_ACTIONS, TF_BUILD...) non-interactive and would override Interactive.
            Enrichment = new Spectre.Console.ProfileEnrichment { UseDefaultEnrichers = false },
        });
        created.Profile.Width = 400;
        return created;
    }

    /// <summary>Runs the stub child in one mode through the facade parser; options read extra arguments from $args[1].</summary>
    private static PSObject Native(Runspace runspace, string mode, string options, params object[] extra)
    {
        string[] command = StubCommand(mode);
        string script = "$command = $args[0]; $options = @(" + options + "); if ($options -notcontains '-AsObject') { $options = @('-AsObject') + $options }; "
            + "$o = Read-QuietArguments -Arguments ($options + @('--') + $command); Invoke-QuietCall $o";
        return DeliveryCmdletCases.Script(runspace, script, [command, .. extra]).Single();
    }

    /// <summary>Runs the echo stub with one more argument, which holds a value to redact; options read extra arguments from $args[1].</summary>
    private static PSObject Redacted(Runspace runspace, string options, params object[] extra) =>
        DeliveryCmdletCases.Script(runspace, "$o = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7)," + options + ",'--') + $args[0] + 'tok-s3cret'); Invoke-QuietCall $o", [StubCommand("echo"), .. extra]).Single();

    /// <summary>The stub child's command line in one mode, executable first.</summary>
    private static string[] StubCommand(string mode) => [EngineCaseHost.FileName, .. EngineCaseHost.PrefixArguments, EngineDiagnosticsCases.StubArgument, mode];

    /// <summary>Every text a frozen value holds, through its dictionaries and sequences.</summary>
    private static IEnumerable<string> Texts(object? value) => value switch
    {
        string text => [text],
        IDictionary map => map.Values.Cast<object?>().SelectMany(Texts),
        IEnumerable list => list.Cast<object?>().SelectMany(Texts),
        _ => [],
    };

    /// <summary>Converts a member to invariant text.</summary>
    private static string Text(object? container, string name) => Convert.ToString(DeliveryCmdletCases.Member(container!, name), System.Globalization.CultureInfo.InvariantCulture) ?? "";

    /// <summary>Comma-joined code/phase pairs of a result's errors.</summary>
    private static string Phases(object result) => DeliveryCmdletCases.Member(result, "Error") is IEnumerable list
        ? string.Join(",", list.Cast<object>().Select(item => item is IDictionary map ? $"{map["Code"]}/{map["Phase"]}" : Convert.ToString(item))) : "";

    /// <summary>Summarises a result and its errors for a failure message.</summary>
    private static string Dump(object result)
    {
        string errors = DeliveryCmdletCases.Member(result, "Error") is IEnumerable list
            ? string.Join(";", list.Cast<object>().Select(item => item is IDictionary map ? $"{map["Code"]}:{map["Message"]}" : Convert.ToString(item))) : "";
        return $"Outcome={Text(result, "Outcome")} Exit={Text(result, "ExitCode")} Errors=[{errors}]";
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
