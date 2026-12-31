using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Text.Json;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Every field of an invocation result, the release of each engine invocation, handler plans and the reported failures of the invocation cmdlets.</summary>
internal static class InvocationResultCases
{
    /// <summary>Registers the cases; they run the stub child of this assembly in the shared runspace, on an in-process engine.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace with the Core cmdlets.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quiet-invocation-results-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        object? hosting = null;
        var setup = new CaseSetup(() =>
        {
            hosting = CaseSetup.Settings["engine.hosting"];
            CaseSetup.Settings["engine.hosting"] = "InProcess";
            try { EngineLifecycle.Stop(1); } catch (Exception) { QuietSession.Engine = null; }
        });
        run = setup.Wrap(run);
        string binary = Path.GetFileNameWithoutExtension(EngineCaseHost.FileName);
        DeliveryCmdletCases.Script(runspace, "param($echo, $hang) $global:quietEcho = $echo; $global:quietEchoArguments = $echo[1..($echo.Count - 1)]; $global:quietHang = $hang", [Stub("echo"), Stub("hang")]);
        try
        {
            await run("a call runtime takes a fresh identity, the caller's state, the telemetry setting and the payloads a seam returns", () =>
            {
                string seen = (string)DeliveryCmdletCases.Script(runspace, "$global:quietState = @{K=1}; $o = Read-QuietArguments -Arguments (@('-AsObject','-State',$global:quietState,'-SuccessExitCodes',@(7),'-OnStdOut',{},"
                    + "'-OnComplete',{param($r) $r.State.K = 2; $r.InvocationId + '|' + $r.RootId},'--') + $global:quietEcho); (Invoke-QuietCall $o).Data + '|' + $global:quietState.K").Single().BaseObject;
                string[] parts = seen.Split('|');
                Require(parts.Length == 3 && parts[0].Length == 32 && parts[0].All(char.IsAsciiHexDigitLower) && parts[1] == parts[0] && parts[2] == "2", "Runtime identity and state: " + seen);
                object? telemetry = CaseSetup.Settings["telemetry.enabled"];
                CaseSetup.Settings["telemetry.enabled"] = true;
                try
                {
                    // The seam records the start, keeps the engine from preparing storage and answers the save itself, so nothing is measured.
                    string observed = Convert.ToString(DeliveryCmdletCases.Script(runspace, "& { $global:quietPrepared = $null; $global:quietBlocks = 0; function Send-QuietRequest { param($header, $payload) "
                        + "if ($header.Action -eq 'save') { return [pscustomobject]@{Header=[pscustomobject]@{Data=$null}} }; "
                        + "if ($header.Action -eq 'start') { $global:quietPrepared = $header.PrepareMeasurements; $header.PrepareMeasurements = $false }; "
                        + "[Quietly.EngineClient]::Send([Quietly.QuietSession]::Engine, $header, $payload, 30) }; "
                        + "$o = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-OnStdOut',{ $global:quietBlocks++ },'--') + $global:quietEcho); $null = Invoke-QuietCall $o; "
                        + "[string]$global:quietPrepared + '|' + ($global:quietBlocks -gt 0) }").Single().BaseObject, System.Globalization.CultureInfo.InvariantCulture) ?? "";
                    Require(observed == "True|True", "The telemetry setting or the seam payloads were lost: " + observed);
                }
                finally { CaseSetup.Settings["telemetry.enabled"] = telemetry; }
                return Task.CompletedTask;
            });

            await run("a direct call result carries its summary, truncation, request, measurement, execution, completeness and saved recall", () =>
            {
                string root = Path.Combine(directory, "fields");
                PSObject full = Call(runspace, "'-SaveRecall','-RecallRoot',$root,'-Zip','-Compress',0,'-InputText','f','-SuccessExitCodes',@(7),'-OnStdOut',{}", "$o.MeasurePhases = $true; $o.HandlerArguments = @{V=1}; ", root);
                Require(Holds(runspace, full, "$r.Outcome -eq 'Success' -and $r.Summary -eq 'Native command processed.'"), "Summary: " + Dump(runspace, full));
                Require(Holds(runspace, full, "$r.Truncation.Applied -eq $false -and $r.Truncation.Reasons -is [array] -and $r.Truncation.Reasons.Count -eq 0"), "Truncation");
                Require(Holds(runspace, full, "$r.Internal.ContainsKey('Handler') -and $r.Internal.ContainsKey('Administrative') -and $r.Internal.Administrative -eq $false"), "Internal keys");
                Require(Equals(Eval(runspace, full, "$r.Internal.Request.FilePath"), Path.GetFullPath(EngineCaseHost.FileName)), "The resolved executable was not kept: " + Eval(runspace, full, "$r.Internal.Request.FilePath"));
                Require(Holds(runspace, full, "-not $r.Internal.Request.ContainsKey('HandlerArguments')"), "The caller's handler arguments stayed in the retained request");
                Require(Holds(runspace, full, "$null -ne $r.Measurement.Allocation"), "The allocation was not measured");
                Require(Holds(runspace, full, "$r.Execution.State -eq 'Finalized' -and $r.Execution.ElapsedMs -is [double] -and $r.Execution.CallbackMs -is [double] -and $r.Execution.Children -eq 0 -and $r.Execution.EffectStatus -eq 'Executed' -and @($r.Execution.Issues).Count -eq 0 -and $r.Execution.Native.Outcome -eq 'Success'"), "Execution fields");
                Require(Holds(runspace, full, "$r.Completeness.Source -eq $true -and $r.Completeness.Analysis -eq $true"), "Completeness");
                Require(Holds(runspace, full, "$r.Recall.SourceComplete -eq $true -and $r.Recall.Transport.CompressionLevel -eq 0 -and [IO.File]::Exists($r.Recall.StoragePath + '.zip')"), "A stored ZIP");
                Require(Holds(runspace, full, "$p = $r.Measurement.Phases; $p.ResultConstructionMs -is [double] -and $p.ContainsKey('MetadataProjectionMs') -and $p.ContainsKey('SaveRoundTripMs') -and $p.ContainsKey('Storage')"), "Phases");
                PSObject strongest = Call(runspace, "'-SaveRecall','-RecallRoot',$root,'-Zip','-Compress',9,'-SuccessExitCodes',@(7),'-OnStdOut',{}", "", root);
                Require(Holds(runspace, strongest, "$r.Recall.Transport.CompressionLevel -eq 9"), "Compress 9 was not applied");
                PSObject standard = Call(runspace, "'-SaveRecall','-RecallRoot',$root,'-Zip','-SuccessExitCodes',@(7),'-OnStdOut',{}", "$o.MeasurePhases = $false; ", root);
                Require(Holds(runspace, standard, "$r.Recall.Transport.CompressionLevel -eq 6 -and $null -eq $r.Measurement.PSObject.Properties['Phases']"), "The default level or a disabled phase measurement");
                PSObject unzipped = Call(runspace, "'-SaveRecall','-RecallRoot',$root,'-SuccessExitCodes',@(7),'-OnStdOut',{}", "$o.Zip = $false; ", root);
                Require(Holds(runspace, unzipped, "$null -eq $r.Recall.Transport -and -not [IO.File]::Exists($r.Recall.StoragePath + '.zip')"), "Zip false exported an archive");
                // The deadline kills the hanging child, so the call ends long before the child would exit by itself.
                var timing = System.Diagnostics.Stopwatch.StartNew();
                PSObject timedOut = DeliveryCmdletCases.Script(runspace, "$o = Read-QuietArguments -Arguments (@('-AsObject','-TimeoutSeconds',1,'-OnStdOut',{},'--') + $global:quietHang); Invoke-QuietCall $o").Single();
                Require(Holds(runspace, timedOut, "$r.Outcome -eq 'Timeout' -and $r.Completeness.Source -eq $false") && timing.Elapsed < TimeSpan.FromSeconds(20), "A timed-out call: " + Dump(runspace, timedOut) + " after " + timing.Elapsed);
                Require(LiveInvocations() == 0, "An engine invocation was not released");
                return Task.CompletedTask;
            });

            await run("a call resolves its executable from the PowerShell location, delivers JSON within the item budget and releases only an invocation it started", () =>
            {
                string host = Path.GetFullPath(EngineCaseHost.FileName);
                string leaf = "." + Path.DirectorySeparatorChar + Path.GetFileName(host);
                PSObject located = DeliveryCmdletCases.Script(runspace, "param($directory, $leaf) $paths = $ExecutionContext.SessionState.Path; $previous = $paths.CurrentLocation.Path; $null = $paths.SetLocation($directory); "
                    + "try { $o = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-OnStdOut',{},'--',$leaf) + $global:quietEchoArguments); Invoke-QuietCall $o } finally { $null = $paths.SetLocation($previous) }",
                    Path.GetDirectoryName(host)!, leaf).Single();
                Require(Holds(runspace, located, "$r.Outcome -eq 'Success'"), "A path relative to the location did not run: " + Dump(runspace, located));
                Require(Equals(Eval(runspace, located, "$r.Internal.Request.FilePath"), host), "The request kept the relative path: " + Eval(runspace, located, "$r.Internal.Request.FilePath"));
                string Delivered(string options)
                {
                    string text = (string)DeliveryCmdletCases.Script(runspace, "$o = Read-QuietArguments -Arguments (@('-AsJson'," + options + "'-SuccessExitCodes',@(7),'-OnStdOut',{},'--') + $global:quietEcho); $o.Data = @(1, 2, 3); Invoke-QuietCall $o").Single().BaseObject;
                    using JsonDocument parsed = JsonDocument.Parse(text);
                    return parsed.RootElement.GetProperty("Data").GetArrayLength() + "|" + parsed.RootElement.GetProperty("Truncation").GetProperty("Applied").GetBoolean();
                }
                Require(Delivered("") == "3|False", "The configured item budget was not applied: " + Delivered(""));
                Require(Delivered("'-MaxItems',1,") == "1|True", "The requested item budget was not applied: " + Delivered("'-MaxItems',1,"));
                string actions = (string)DeliveryCmdletCases.Script(runspace, "& { $global:quietActions = @(); function Send-QuietRequest { param($header, $payload) $global:quietActions += $header.Action; [Quietly.EngineClient]::Send([Quietly.QuietSession]::Engine, $header, $payload, 30) }; "
                    + "$r = Invoke-QuietCall (Read-QuietArguments -Arguments @('-AsObject','-OnStdOut',{},'--','missing-tool-x')); $r.Outcome + '|' + ($global:quietActions -join ',') }").Single().BaseObject;
                Require(actions == "Failed|", "A call that never started sent a request: " + actions);
                // An engine that completes without an execution snapshot leaves the call a success with no native details.
                // The reply members are properties, as the engine's own replies are: PropertyReader does not read hashtable keys.
                string bare = (string)DeliveryCmdletCases.Script(runspace, "& { function Send-QuietRequest { param($header, $payload) $reply = [Quietly.EngineClient]::Send([Quietly.QuietSession]::Engine, $header, $payload, 30); "
                    + "if ($header.Action -eq 'next' -and $reply.Header.Data.Completed) { [pscustomobject]@{Header=[pscustomobject]@{Data=[pscustomobject]@{Completed=$true}}; Payload=$reply.Payload} } else { $reply } }; "
                    + "$r = Invoke-QuietCall (Read-QuietArguments -Arguments (@('-AsObject','-OnStdOut',{},'--') + $global:quietEcho)); $r.Outcome + '|' + ($null -eq $r.Execution.Native) + '|' + $r.Completeness.Source }").Single().BaseObject;
                Require(bare == "Success|True|True", "A completion without a snapshot: " + bare);
                return Task.CompletedTask;
            });

            await run("failures name their phase and message, and a recorded call without a handler runs but handler arguments never fall back", () =>
            {
                string unstarted = "& { function Send-QuietRequest { param($header, $payload) if ($header.Action -eq 'start') { throw 'seam start failed' }; [Quietly.EngineClient]::Send([Quietly.QuietSession]::Engine, $header, $payload, 30) }; "
                    + "$o = Read-QuietArguments -Arguments (@('-AsObject','-OnStdOut',{},'--') + $global:quietHang); Invoke-QuietCall $o }";
                PSObject refused = DeliveryCmdletCases.Script(runspace, unstarted).Single();
                Require(Holds(runspace, refused, "$n = $r.Execution.Native; $n.SourceComplete -eq $false -and $n.State -eq 'Finalized' -and $n.ContainsKey('ExitCode') -and $n.Error -eq 'NativeStartUnconfirmed'"), "An unconfirmed start: " + Dump(runspace, refused));
                Require(Holds(runspace, refused, "$e = $r.Error[0]; $e.Code -eq 'InvocationFailed' -and $e.Phase -eq 'Running' -and $e.Message -eq 'seam start failed'"), "The start failure entry");
                Require(LiveInvocations() == 0, "An unconfirmed start was not released");
                // A plain call starts the engine again, so the seam below forwards the start and fails only the reads.
                Require(Holds(runspace, Call(runspace, "'-SuccessExitCodes',@(7),'-OnStdOut',{}", "", ""), "$r.Outcome -eq 'Success'") && QuietSession.Engine is not null, "The engine did not start for the undrained call");
                // The seam fails every read, so the cancellation cannot drain and the native effect stays unknown.
                PSObject undrained = DeliveryCmdletCases.Script(runspace, "& { $global:seamStarted = $false; function Send-QuietRequest { param($header, $payload) if ($header.Action -eq 'start') { $global:seamStarted = $true }; "
                    + "if ($header.Action -eq 'next' -and $global:seamStarted) { throw 'seam read failed' }; [Quietly.EngineClient]::Send([Quietly.QuietSession]::Engine, $header, $payload, 30) }; "
                    + "$o = Read-QuietArguments -Arguments (@('-AsObject','-OnStdOut',{},'--') + $global:quietHang); Invoke-QuietCall $o }").Single();
                Require(Holds(runspace, undrained, "$n = $r.Execution.Native; $n.SourceComplete -eq $false -and $n.EffectStatus -eq 'Unknown' -and $n.Outcome -eq 'Failed' -and $null -eq $n.PSObject.Properties['Error'] -and $r.Completeness.Source -eq $false -and $r.Error[0].Message -like '*seam read failed*'"), "An undrained call: " + Dump(runspace, undrained));
                Require(LiveInvocations() == 0, "An undrained invocation was not released");
                string root = Path.Combine(directory, "failing");
                PSObject unpublished = Call(runspace, "'-SaveRecall','-RecallRoot',$root,'-SuccessExitCodes',@(7),'-OnComplete',{param($rt) $d = $rt.RecallWriter.DirectoryPath; [IO.File]::Delete($d + '/manifest.json'); $null = [IO.Directory]::CreateDirectory($d + '/manifest.json')}", "", root);
                Require(Holds(runspace, unpublished, "$e = $r.Error[0]; $r.Outcome -eq 'Failed' -and $e.Code -eq 'RecallSaveFailed' -and $e.Phase -eq 'SaveRecall' -and $e.Message.Length -gt 0"), "A failed recall save: " + Dump(runspace, unpublished));
                PSObject orphan = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerArguments=@{V=1}}", EngineCaseHost.FileName).Single();
                Require(Holds(runspace, orphan, "$e = $r.Error[0]; $r.Outcome -eq 'Unsupported' -and $e.Code -eq 'HandlerNotFound' -and $e.Phase -eq 'Resolve' -and $e.Message -eq 'No compatible handler is registered. Supply -OnOutput, -OnStdOut, -OnStdErr or -OnComplete for direct execution.'"), "A missing handler: " + Dump(runspace, orphan));
                PSObject recordedOrphan = DeliveryCmdletCases.Script(runspace, "param($root) $o = Read-QuietArguments -Arguments (@('-AsObject','-SaveRecall','-RecallRoot',$root,'--') + $global:quietEcho); $o.HandlerArguments = @{V=1}; Invoke-QuietCall $o", root).Single();
                Require(Holds(runspace, recordedOrphan, "$r.Outcome -eq 'Unsupported'"), "Handler arguments fell back to a recorded direct call: " + Dump(runspace, recordedOrphan));
                PSObject recorded = DeliveryCmdletCases.Script(runspace, "param($root) $o = Read-QuietArguments -Arguments (@('-AsObject','-SaveRecall','-RecallRoot',$root,'-SuccessExitCodes',@(7),'--') + $global:quietEcho); Invoke-QuietCall $o", root).Single();
                Require(Holds(runspace, recorded, "$r.Outcome -eq 'Success' -and $r.ExitCode -eq 7 -and $r.Recall.RetainedBytes -gt 0"), "A recorded call without a callback did not run: " + Dump(runspace, recorded));
                DeliveryCmdletCases.ExpectReported(runspace, typeof(Quietly.Cmdlets.InvokeQuietCallCommand), "Invoke-QuietCall @{RecallId='not-an-identity'}");
                return Task.CompletedTask;
            });

            await run("a handler call reports its children: issues with every field, an unknown effect when any child is unknown, and merged sources", () =>
            {
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'result-mixed' @{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) "
                    + "$a = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-OnStdOut',{},'--') + $global:quietEcho); $null = Invoke-QuietCall $a; "
                    + "$b = Read-QuietArguments -Arguments (@('-AsObject','-TimeoutSeconds',1,'-OnStdOut',{},'--') + $global:quietHang); $null = Invoke-QuietCall $b; $rt.State.DetectedVersion}}");
                try
                {
                    PSObject mixed = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='result-mixed'}", EngineCaseHost.FileName).Single();
                    Require(Holds(runspace, mixed, "$r.Outcome -eq 'Timeout' -and $r.Data -eq '1.0' -and $r.Summary -eq 'Business command processed.' -and $r.Execution.Children -eq 2 -and $r.Execution.EffectStatus -eq 'Unknown'"), "Mixed children: " + Dump(runspace, mixed));
                    Require(Holds(runspace, mixed, "$i = @($r.Execution.Issues); $i.Count -eq 1 -and $i[0].InvocationId.Length -gt 0 -and $i[0].Outcome -eq 'Timeout' -and $i[0].EffectStatus -eq 'Unknown' -and $i[0].ContainsKey('Error')"), "Issue fields");
                    Require(Holds(runspace, mixed, "$r.Internal.Sources.Count -eq 2 -and $r.Completeness.Source -eq $false"), "Merged child sources: " + Eval(runspace, mixed, "$r.Internal.Sources.Count"));
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler 'result-mixed'"); }
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'result-observed' @{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Summary='Observed.';Execute={param($rt) "
                    + "$a = Read-QuietArguments -Arguments (@('-AsObject','-SuccessExitCodes',@(7),'-OnStdOut',{},'--') + $global:quietEcho); $null = Invoke-QuietCall $a; 'ok'}}");
                try
                {
                    PSObject observed = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='result-observed'}", EngineCaseHost.FileName).Single();
                    Require(Holds(runspace, observed, "$r.Outcome -eq 'Success' -and $r.Summary -eq 'Observed.' -and $r.Execution.EffectStatus -eq 'Observed' -and @($r.Execution.Issues).Count -eq 0 -and $r.Completeness.Source -eq $true -and $r.Completeness.Analysis -eq $true"), "An observed child: " + Dump(runspace, observed));
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler 'result-observed'"); }
                Require(LiveInvocations() == 0, "A child invocation was not released");
                return Task.CompletedTask;
            });

            await run("handler plans run despite Data with Arguments, check and run their cleanup, inherit the caller's directory and environment, and accept every plan option", () =>
            {
                string work = Path.Combine(directory, "plan-work");
                Directory.CreateDirectory(work);
                PSObject Plan(string factory) => Handled(runspace, binary, "CallbackFactory={param($rt) " + factory + "}", work);
                Require(Holds(runspace, Plan("@{Data=1;Arguments=$global:quietEchoArguments;Options=@{SuccessExitCodes=@(7);OnComplete={param($c) 'ran'}}}"), "$r.Outcome -eq 'Success' -and $r.Data -eq 'ran'"), "A plan with Data and Arguments did not run");
                PSObject badCleanup = Plan("@{Arguments=$global:quietEchoArguments;Options=@{SuccessExitCodes=@(7);OnStdOut={}};Cleanup='text'}");
                Require(Dump(runspace, badCleanup).Contains("CallbackMustBeScriptBlock: Cleanup", StringComparison.Ordinal), "A text cleanup was accepted: " + Dump(runspace, badCleanup));
                PSObject noisy = Plan("@{Arguments=$global:quietEchoArguments;Options=@{SuccessExitCodes=@(7);OnStdOut={}};Cleanup={'noise'}}");
                Require(Dump(runspace, noisy).Contains("CallbackUnexpectedOutput", StringComparison.Ordinal), "A cleanup output was accepted: " + Dump(runspace, noisy));
                DeliveryCmdletCases.Script(runspace, "$global:quietPlanText = ''");
                PSObject inherited = Plan("@{Arguments=$global:quietEchoArguments;Options=@{SuccessExitCodes=@(7);OnStdOut={param($e) $global:quietPlanText += $e.Text}}}");
                using (var echo = JsonDocument.Parse((string)DeliveryCmdletCases.Script(runspace, "$global:quietPlanText").Single().BaseObject))
                    Require(Holds(runspace, inherited, "$r.Outcome -eq 'Success'") && echo.RootElement.GetProperty("Set").GetString() == "parent"
                        && Path.GetFullPath(echo.RootElement.GetProperty("Directory").GetString()!).TrimEnd(Path.DirectorySeparatorChar) == Path.GetFullPath(work).TrimEnd(Path.DirectorySeparatorChar),
                        "The plan child did not inherit the caller's environment and directory: " + echo.RootElement);
                foreach (string option in new[] { "WorkingDirectory", "Environment", "Role", "Data", "State", "OnOutput", "OnStdOut", "OnStdErr", "OnComplete", "TimeoutSeconds", "DrainTimeoutSeconds",
                    "ReadBlockBytes", "MaxRecordBytes", "Transport", "TerminalSize", "InputText", "InputBytes", "InputPath", "Interaction", "CancellationFile", "CancellationToken",
                    "SuccessExitCodes", "Encoding", "StdOutEncoding", "StdErrEncoding", "RecordDelimiter", "RecordByte", "Redact" })
                {
                    // A refused value fails later, in the argument parser: only an unknown name is refused as a plan option.
                    string text = Dump(runspace, Plan("@{Arguments=$global:quietEchoArguments;Options=@{" + option + "=$null}}"));
                    Require(!text.Contains("InvalidQuietHandlerPlanOption", StringComparison.Ordinal), option + " was refused as a plan option: " + text);
                }
                Require(LiveInvocations() == 0, "A plan invocation was not released");
                return Task.CompletedTask;
            });

            await run("handler registration checks its callbacks, fills its defaults, probes versions with one boolean and reports its failures", () =>
            {
                foreach (string field in new[] { "Execute", "CallbackFactory", "ProbeFactory" })
                {
                    string definition = "@{Binary='x';VersionRange='*';TestVersion={$true};" + (field == "Execute" ? "" : "Execute={1};") + field + "='text'}";
                    DeliveryCmdletCases.Expect(runspace, "HandlerCallbackMustBeScriptBlock", "Register-QuietHandler 'bad-" + field + "' " + definition);
                }
                DeliveryCmdletCases.ExpectReported(runspace, typeof(Quietly.Cmdlets.RegisterQuietHandlerCommand), "Register-QuietHandler 'missing' @{VersionRange='*';TestVersion={$true};Execute={1}}");
                DeliveryCmdletCases.ExpectReported(runspace, typeof(Quietly.Cmdlets.ResolveQuietHandlerCommand), "Resolve-QuietHandler 'text'");
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'result-defaults' @{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) 'yes'};Probe={'1.0'};Execute={param($rt) 1}}");
                try
                {
                    PSObject view = DeliveryCmdletCases.Script(runspace, "Get-QuietHandler | Where-Object Id -eq 'result-defaults'").Single();
                    Require(Equals(DeliveryCmdletCases.Member(view, "ModuleVersion"), "0.1.0") && Equals(DeliveryCmdletCases.Member(view, "Qualification"), "NotQualified")
                        && DeliveryCmdletCases.Member(view, "Documentation") is object[] { Length: 0 } && DeliveryCmdletCases.Member(view, "SupportedForms") is object[] { Length: 0 }, "Handler defaults");
                    PSObject refused = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='result-defaults'}", EngineCaseHost.FileName).Single();
                    Require(Dump(runspace, refused).Contains("VersionPredicateMustReturnOneBoolean", StringComparison.Ordinal), "A text version predicate was accepted: " + Dump(runspace, refused));
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler 'result-defaults'"); }
                return Task.CompletedTask;
            });
        }
        finally
        {
            try { EngineLifecycle.Stop(1); } catch (Exception) { QuietSession.Engine = null; }
            if (setup.Done) CaseSetup.Settings["engine.hosting"] = hosting;
            DeliveryCmdletCases.Script(runspace, "$global:quietEcho = $null; $global:quietEchoArguments = $null; $global:quietHang = $null; $global:quietPlanText = $null");
            try { Directory.Delete(directory, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>Registers the cases of the resolver, the final result properties, the result classification and the invocation policy.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace with the Core cmdlets.</param>
    internal static async Task RunUnitsAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        await run("the executable resolver honours relative paths, an empty name, PATH and PATHEXT, and names a missing command", () =>
        {
            string directory = Path.Combine(Path.GetTempPath(), "quiet-resolver-" + Guid.NewGuid().ToString("N"));
            string tools = Path.Combine(directory, "sub");
            Directory.CreateDirectory(tools);
            string? path = Environment.GetEnvironmentVariable("PATH"), extensions = Environment.GetEnvironmentVariable("PATHEXT");
            try
            {
                string tool = Path.Combine(tools, OperatingSystem.IsWindows() ? "tool.exe" : "tool");
                File.WriteAllText(tool, "x");
                if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(tool, UnixFileMode.UserRead | UnixFileMode.UserExecute);
                string relative = "sub" + Path.DirectorySeparatorChar + Path.GetFileName(tool);
                Require(ApplicationResolver.Resolve(relative, directory) == tool, "A relative path with the platform separator was searched on PATH");
                Require(Throws(() => ApplicationResolver.Resolve("missing-tool-x", directory)) == "The term 'missing-tool-x' is not recognized as a name of a cmdlet, function, script file, or executable program.", "The missing command message");
                if (OperatingSystem.IsWindows())
                {
                    // A file named after an extension alone never answers an empty name.
                    File.WriteAllText(Path.Combine(tools, ".EXE"), "x");
                    Environment.SetEnvironmentVariable("PATH", tools);
                    Require(Throws(() => ApplicationResolver.Resolve("", directory)) is not null, "An empty name resolved");
                    Environment.SetEnvironmentVariable("PATHEXT", null);
                    Require(string.Equals(ApplicationResolver.Resolve("tool", directory), tool, StringComparison.OrdinalIgnoreCase), "The default PATHEXT did not find an .exe");
                    Environment.SetEnvironmentVariable("PATHEXT", ".CMD");
                    Require(Throws(() => ApplicationResolver.Resolve("tool", directory)) is not null, "PATHEXT was ignored");
                }
                Environment.SetEnvironmentVariable("PATH", null);
                Require(Throws(() => ApplicationResolver.Resolve("tool", directory)) is { Length: > 0 }, "A bare name resolved without PATH");
            }
            finally
            {
                Environment.SetEnvironmentVariable("PATH", path);
                Environment.SetEnvironmentVariable("PATHEXT", extensions);
                Directory.Delete(directory, true);
            }
            return Task.CompletedTask;
        });

        await run("a final property replaces an earlier member, and a result is classified on its outcome, completeness and errors without predicate reentry", () =>
        {
            var replaced = new PSObject();
            replaced.Properties.Add(new PSNoteProperty("Execution", "earlier"));
            FinalProperties.Set(replaced, "Execution", "final");
            FinalProperties.Set(replaced, "Execution", "last");
            Require(Equals(replaced.Properties["Execution"].Value, "last"), "A final property did not replace the earlier member");
            PSObject Result(string outcome, bool source, bool analysis)
            {
                var result = new PSObject();
                result.Properties.Add(new PSNoteProperty("Outcome", outcome));
                result.Properties.Add(new PSNoteProperty("Error", Array.Empty<object>()));
                FinalProperties.Set(result, "Completeness", new Hashtable { ["Source"] = source, ["Analysis"] = analysis });
                Quietly.Cmdlets.ResultMethods.Attach(result);
                return result;
            }
            bool Succeeds(PSObject result) => LanguagePrimitives.IsTrue(DeliveryCmdletCases.Script(runspace, "param($r) $global:quietHit = $false; $null = $r.OnSuccess({ $global:quietHit = $true }); $global:quietHit", result).Single().BaseObject);
            Require(Succeeds(Result("Success", true, true)), "A complete success was not a success");
            Require(!Succeeds(Result("Failed", true, true)), "A failed outcome was a success");
            Require(!Succeeds(Result("Success", false, true)), "An incomplete source was a success");
            Require(!Succeeds(Result("Success", true, false)), "An incomplete analysis was a success");
            DeliveryCmdletCases.Expect(runspace, "QuietResultPredicateReentry", "param($r) $null = $r.AsSuccessWhen({ $null = $r.AsFailureWhen({ $true }); $true }); $null = $r.OnSuccess({})", Result("Success", true, true));
            return Task.CompletedTask;
        });

        await run("the invocation policy keeps a parsed policy, gives a watched script no UI, lets an explicit format keep the UI outside Watch and refuses zero lines", () =>
        {
            InvocationPolicy agent = InvocationPolicy.Resolve(new Hashtable { ["Mode"] = "Agent" }, false);
            Require(InvocationPolicy.ForRequest(new Hashtable { ["InvocationPolicy"] = agent }) == agent, "A parsed policy was resolved again");
            Require(InvocationPolicy.Resolve(new Hashtable { ["Timer"] = TimeSpan.FromSeconds(1), ["Mode"] = "Script" }, false, interactiveConsole: true).UiMaxLines is null, "A watched script with an explicit mode got the UI");
            Require(InvocationPolicy.Resolve(new Hashtable { ["Timer"] = TimeSpan.FromSeconds(1) }, false, interactiveConsole: true).UiMaxLines == 1, "A watched call on a console lost its UI");
            InvocationPolicy user = InvocationPolicy.Resolve(new Hashtable { ["Mode"] = "User", ["AsJson"] = true, ["UI"] = true }, false);
            Require(user.UiMaxLines == 1 && user.Delivery == InvocationDelivery.Json, "An explicit format outside Watch dropped the UI");
            Require(Throws(() => InvocationPolicy.Resolve(new Hashtable { ["UI"] = true, ["MaxLines"] = 0 }, false)) == "MaxLinesMustBePositive", "Zero lines were accepted");
            Require(InvocationPolicy.Resolve(new Hashtable { ["UI"] = true, ["MaxLines"] = 1 }, false).UiMaxLines == 1, "One line was refused");
            Require(InvocationPolicy.Resolve(new Hashtable(), false, interactiveConsole: true).UiMaxLines is null, "A console alone gave an unwatched script call the UI");
            Require(Throws(() => InvocationPolicy.Resolve(new Hashtable { ["Mode"] = "Agent", ["AsObject"] = true }, false)) == "AgentModeRequiresJsonOrYaml", "An agent call delivered objects");
            return Task.CompletedTask;
        });
    }

    /// <summary>Message of the failure an action raises, or null when it succeeds.</summary>
    private static string? Throws(Action action)
    {
        try { action(); return null; }
        catch (Exception error) { return error.Message; }
    }

    /// <summary>Runs the echo stub with facade options, an optional edit of the parsed request and the extra value $root.</summary>
    private static PSObject Call(Runspace runspace, string options, string edit, string root) =>
        DeliveryCmdletCases.Script(runspace, "param($root) $o = Read-QuietArguments -Arguments (@('-AsObject'," + options + ",'--') + $global:quietEcho); " + edit + "Invoke-QuietCall $o", root).Single();

    /// <summary>Registers one handler for the stub, calls it from a working directory with one environment variable, and unregisters it.</summary>
    private static PSObject Handled(Runspace runspace, string binary, string callbacks, string work)
    {
        DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'result-plan' @{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};" + callbacks + "}");
        try
        {
            return DeliveryCmdletCases.Script(runspace, "param($path, $work) Invoke-QuietCall @{FilePath=$path;Environment=@{QUIET_CHANNEL_SET='parent'};WorkingDirectory=$work;AsObject=$true;HandlerId='result-plan';HandlerArguments=@{V=1}}",
                EngineCaseHost.FileName, work).Single();
        }
        finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler 'result-plan'"); }
    }

    /// <summary>The stub child's command line in one mode, executable first.</summary>
    private static string[] Stub(string mode) => [EngineCaseHost.FileName, .. EngineCaseHost.PrefixArguments, EngineDiagnosticsCases.StubArgument, mode];

    /// <summary>Evaluates a PowerShell expression over a result bound to $r.</summary>
    private static object? Eval(Runspace runspace, object result, string expression) => DeliveryCmdletCases.Script(runspace, "param($r) " + expression, result).LastOrDefault()?.BaseObject;

    /// <summary>True when a PowerShell condition over $r holds.</summary>
    private static bool Holds(Runspace runspace, object result, string condition) => LanguagePrimitives.IsTrue(Eval(runspace, result, condition));

    /// <summary>Outcome and errors of a result, for failure messages.</summary>
    private static string Dump(Runspace runspace, object result) => Convert.ToString(Eval(runspace, result, "'Outcome=' + $r.Outcome + ' Errors=[' + ((@($r.Error) | ForEach-Object { $_.Code + ':' + $_.Message }) -join ';') + ']'"), System.Globalization.CultureInfo.InvariantCulture) ?? "";

    /// <summary>Native invocations the in-process engine still owns.</summary>
    private static int LiveInvocations()
    {
        // A session that dropped its engine disposed every invocation the engine owned.
        if (QuietSession.Engine is null) return 0;
        object host = QuietSession.Engine.Host ?? throw new InvalidOperationException("The cases need the in-process engine");
        const BindingFlags Private = BindingFlags.NonPublic | BindingFlags.Instance;
        object session = host.GetType().GetField("session", Private)!.GetValue(host)!;
        return ((ICollection)session.GetType().GetField("invocations", Private)!.GetValue(session)!).Count;
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
