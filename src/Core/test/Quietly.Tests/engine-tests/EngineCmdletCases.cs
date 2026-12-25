using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Quietly;
using Quietly.Cmdlets;

/// <summary>The engine cmdlets in a runspace: lazy start, one request, identity, allocations and stop, in both hosting modes.</summary>
internal static class EngineCmdletCases
{
    /// <summary>Registers the cases; the session configuration and engine are restored afterwards.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="moduleRoot">Module root containing the built engine.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, string moduleRoot)
    {
        QuietSession.Initialize(moduleRoot);
        var state = InitialSessionState.CreateDefault2();
        foreach (var (name, type) in new (string, Type)[] {
            ("Start-QuietEngine", typeof(StartQuietEngineCommand)), ("Send-QuietRequest", typeof(SendQuietRequestCommand)),
            ("Stop-QuietEngine", typeof(StopQuietEngineCommand)), ("Get-QuietEngine", typeof(GetQuietEngineCommand)), ("Get-QuietlyGain", typeof(GetQuietlyGainCommand)), ("ConvertTo-QuietJson", typeof(ConvertToQuietJsonCommand)) })
            state.Commands.Add(new SessionStateCmdletEntry(name, type, null));
        using Runspace runspace = RunspaceFactory.CreateRunspace(state);
        runspace.Open();
        string directory = Path.Combine(Path.GetTempPath(), "quiet-engine-cmdlets-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        object? hosting = null, database = null, telemetry = null;
        var setup = new CaseSetup(() =>
        {
            (hosting, database, telemetry) = (CaseSetup.Settings["engine.hosting"], CaseSetup.Settings["telemetry.database"], CaseSetup.Settings["telemetry.enabled"]);
            CaseSetup.Settings["telemetry.database"] = Path.Combine(directory, "gains.sqlite");
            CaseSetup.Settings["telemetry.enabled"] = false;
        });
        run = setup.Wrap(run);
        try
        {
            await run("the engine cmdlets start lazily, send one request, report one shared process and stop in process", () =>
            {
                CaseSetup.Settings["engine.hosting"] = "InProcess";
                DeliveryCmdletCases.Expect(runspace, "AllocationPrecisionRequiresIncludeAllocations", "Get-QuietEngine -Precise");
                Require(QuietSession.Engine is null, "A refused identity request started the engine");
                Require(DeliveryCmdletCases.Script(runspace, "Start-QuietEngine").Count == 0, "Start wrote output");
                EngineConnection engine = QuietSession.Engine ?? throw new InvalidOperationException("Start registered no engine");
                Require(DeliveryCmdletCases.Script(runspace, "Start-QuietEngine").Count == 0 && ReferenceEquals(QuietSession.Engine, engine), "A second start replaced the running engine");
                PSObject reply = DeliveryCmdletCases.Script(runspace, "Send-QuietRequest @{Action='hello'}").Single();
                Require(PropertyReader.Get(PropertyReader.Get(reply.Properties["Header"].Value, "Data"), "ProtocolVersion") is 1
                    && reply.Properties["Payload"].Value is byte[] { Length: 0 }, "The hello reply lost its data or payload");
                PSObject identity = DeliveryCmdletCases.Script(runspace, "Get-QuietEngine -IncludeAllocations").Single();
                Require(Equals(identity.Properties["Mode"].Value, "InProcess") && Equals(identity.Properties["SessionId"].Value, QuietSession.SessionId)
                    && Equals(identity.Properties["Database"].Value, CaseSetup.Settings["telemetry.database"]) && Convert.ToInt64(identity.Properties["Requests"].Value) >= 2,
                    "The identity lost a field");
                var allocations = (PSObject)identity.Properties["Allocations"].Value;
                Require(allocations.Properties["SharedProcess"].Value is true && ReferenceEquals(allocations.Properties["Caller"].Value, allocations.Properties["Engine"].Value)
                    && ((string)allocations.Properties["Attribution"].Value).StartsWith("All managed threads", StringComparison.Ordinal), "In-process allocations were not one shared sample");
                Require(DeliveryCmdletCases.Script(runspace, "Get-QuietEngine").Single().Properties["Allocations"] is null, "Allocations appeared without the switch");
                DeliveryCmdletCases.Script(runspace, "Stop-QuietEngine");
                Require(QuietSession.Engine is null, "Stop left the engine registered");
                DeliveryCmdletCases.Script(runspace, "Stop-QuietEngine");
                Require(DeliveryCmdletCases.Script(runspace, "Send-QuietRequest @{Action='hello'} ([byte[]]@())").Count == 1 && QuietSession.Engine is not null,
                    "A request without an engine did not start one");
                Require(DeliveryCmdletCases.Script(runspace, "Send-QuietRequest @{Action='hello'} $null").Count == 1, "A request with a null payload was refused");
                // The payload is sent as given: one byte more than a block is refused before the exchange.
                DeliveryCmdletCases.ExpectReported(runspace, typeof(SendQuietRequestCommand), "param($p) Send-QuietRequest @{Action='hello'} $p", new byte[ProtocolSpecification.BlockSize + 1]);
                // With an engine the stop reads the configured timeout, and refuses an invalid one before it touches the engine.
                EngineConnection timed = QuietSession.Engine ?? throw new InvalidOperationException("The refused payload released the engine");
                CaseSetup.Settings["engine.ipcTimeoutSeconds"] = "not a number";
                try { DeliveryCmdletCases.Expect(runspace, "The input string", "Stop-QuietEngine"); }
                finally { CaseSetup.Settings["engine.ipcTimeoutSeconds"] = 30.0; }
                Require(ReferenceEquals(QuietSession.Engine, timed), "A stop with an invalid timeout released the engine");
                DeliveryCmdletCases.Script(runspace, "Stop-QuietEngine");
                return Task.CompletedTask;
            });

            await run("the engine cmdlets report a separate engine process and keep a broken engine visible", () =>
            {
                CaseSetup.Settings["engine.hosting"] = "Process";
                try
                {
                    PSObject identity = DeliveryCmdletCases.Script(runspace, "Get-QuietEngine -IncludeAllocations -Precise").Single();
                    EngineConnection engine = QuietSession.Engine ?? throw new InvalidOperationException("Get-QuietEngine started no engine");
                    var allocations = (PSObject)identity.Properties["Allocations"].Value;
                    Require(Equals(identity.Properties["Mode"].Value, "Process") && allocations.Properties["SharedProcess"].Value is false
                        && Convert.ToInt32(PropertyReader.Get(allocations.Properties["Engine"].Value, "ProcessId")) == engine.Process!.Id, "The process engine sample was not its own");
                    Require(PropertyReader.Get(allocations.Properties["Caller"].Value, "Precise") is true
                        && PropertyReader.Get(allocations.Properties["Engine"].Value, "Precise") is true, "A precise sample was not requested from both processes");
                    engine.Broken = true;
                    DeliveryCmdletCases.Expect(runspace, "EngineDisconnected", "Send-QuietRequest @{Action='hello'}");
                    Require(ReferenceEquals(QuietSession.Engine, engine), "A broken engine was silently replaced");
                    // A shutdown that cannot be written fails the stop, which still releases the engine. The real input stays
                    // open: closing it lets the engine exit first, and stopping an ended process has nothing to fail on.
                    engine.Broken = false;
                    using Stream input = engine.Input!;
                    engine.Input = new MemoryStream([], writable: false);
                    DeliveryCmdletCases.ExpectReported(runspace, typeof(StopQuietEngineCommand), "Stop-QuietEngine");
                    Require(QuietSession.Engine is null, "A failed stop kept the engine");
                    // A registered engine whose process ended is used as is: the request fails instead of starting another engine.
                    DeliveryCmdletCases.Script(runspace, "Start-QuietEngine");
                    EngineConnection dead = QuietSession.Engine ?? throw new InvalidOperationException("Start registered no engine");
                    dead.Process!.Kill();
                    dead.Process.WaitForExit();
                    DeliveryCmdletCases.Expect(runspace, "", "Send-QuietRequest @{Action='hello'}");
                    Require(ReferenceEquals(QuietSession.Engine, dead), "A request replaced an engine whose process ended");
                    dead.Broken = false;
                    DeliveryCmdletCases.Expect(runspace, "", "Get-QuietlyGain");
                    Require(ReferenceEquals(QuietSession.Engine, dead), "A gain report replaced an engine whose process ended");
                    dead.Broken = false;
                    object? enabled = CaseSetup.Settings["telemetry.enabled"];
                    CaseSetup.Settings["telemetry.enabled"] = true;
                    try
                    {
                        string status = (string)DeliveryCmdletCases.Script(runspace, "$r = [pscustomobject][ordered]@{SchemaVersion=1;Outcome='Success';Data=1;InvocationId='t';Context='c';Error=@();"
                            + "Execution=@{State='Finalized';ElapsedMs=0;CallbackMs=0;Children=0;EffectStatus='Observed';Native=$null;Issues=@()};Completeness=[pscustomobject]@{Source=$true;Analysis=$true};"
                            + "Measurement=[pscustomobject]@{Status='CountersOnly'};Deliveries=[Collections.Generic.List[object]]::new();Internal=@{Sources=[ordered]@{};Request=@{};Offline=$false}}; "
                            + "$null = ConvertTo-QuietJson $r -Tokenizer off; $r.Measurement.Status").Single().BaseObject;
                        Require(status == "StorageUnavailable" && ReferenceEquals(QuietSession.Engine, dead), "A delivery measurement replaced an engine whose process ended: " + status);
                    }
                    finally { CaseSetup.Settings["telemetry.enabled"] = enabled; }
                }
                finally { DeliveryCmdletCases.Script(runspace, "Stop-QuietEngine"); }
                Require(QuietSession.Engine is null, "Stop left the process engine registered");
                return Task.CompletedTask;
            });

            await run("the engine cmdlets report an unknown hosting mode with its stable code", () =>
            {
                CaseSetup.Settings["engine.hosting"] = "Elsewhere";
                DeliveryCmdletCases.ExpectReported(runspace, typeof(StartQuietEngineCommand), "Start-QuietEngine");
                DeliveryCmdletCases.ExpectReported(runspace, typeof(GetQuietEngineCommand), "Get-QuietEngine");
                DeliveryCmdletCases.ExpectReported(runspace, typeof(SendQuietRequestCommand), "Send-QuietRequest @{Action='hello'}");
                foreach (string command in new[] { "Start-QuietEngine", "Get-QuietEngine", "Send-QuietRequest @{Action='hello'}" })
                    DeliveryCmdletCases.Expect(runspace, "InvalidEngineMode", command);
                CaseSetup.Settings["engine.ipcTimeoutSeconds"] = "not a number";
                try
                {
                    // Without an engine the stop never reads the timeout.
                    DeliveryCmdletCases.Script(runspace, "Stop-QuietEngine");
                    DeliveryCmdletCases.Expect(runspace, "The input string", "Start-QuietEngine");
                }
                finally { CaseSetup.Settings["engine.ipcTimeoutSeconds"] = 30.0; }
                Require(QuietSession.Engine is null, "A refused start registered an engine");
                return Task.CompletedTask;
            });
        }
        finally
        {
            try { EngineLifecycle.Stop(1); } catch (Exception) { QuietSession.Engine = null; }
            if (setup.Done) (CaseSetup.Settings["engine.hosting"], CaseSetup.Settings["telemetry.database"], CaseSetup.Settings["telemetry.enabled"]) = (hosting, database, telemetry);
            try { Directory.Delete(directory, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
