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
            ("Stop-QuietEngine", typeof(StopQuietEngineCommand)), ("Get-QuietEngine", typeof(GetQuietEngineCommand)) })
            state.Commands.Add(new SessionStateCmdletEntry(name, type, null));
        using Runspace runspace = RunspaceFactory.CreateRunspace(state);
        runspace.Open();
        string directory = Path.Combine(Path.GetTempPath(), "quiet-engine-cmdlets-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        IDictionary values = ConfigurationService.Snapshot(Directory.GetCurrentDirectory()).Values;
        object? hosting = values["engine.hosting"], database = values["telemetry.database"];
        values["telemetry.database"] = Path.Combine(directory, "gains.sqlite");
        try
        {
            await run("the engine cmdlets start lazily, send one request, report one shared process and stop in process", () =>
            {
                values["engine.hosting"] = "InProcess";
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
                    && Equals(identity.Properties["Database"].Value, values["telemetry.database"]) && Convert.ToInt64(identity.Properties["Requests"].Value) >= 2,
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
                DeliveryCmdletCases.Script(runspace, "Stop-QuietEngine");
                return Task.CompletedTask;
            });

            await run("the engine cmdlets report a separate engine process and keep a broken engine visible", () =>
            {
                values["engine.hosting"] = "Process";
                try
                {
                    PSObject identity = DeliveryCmdletCases.Script(runspace, "Get-QuietEngine -IncludeAllocations -Precise").Single();
                    EngineConnection engine = QuietSession.Engine ?? throw new InvalidOperationException("Get-QuietEngine started no engine");
                    var allocations = (PSObject)identity.Properties["Allocations"].Value;
                    Require(Equals(identity.Properties["Mode"].Value, "Process") && allocations.Properties["SharedProcess"].Value is false
                        && Convert.ToInt32(PropertyReader.Get(allocations.Properties["Engine"].Value, "ProcessId")) == engine.Process!.Id, "The process engine sample was not its own");
                    engine.Broken = true;
                    DeliveryCmdletCases.Expect(runspace, "EngineDisconnected", "Send-QuietRequest @{Action='hello'}");
                    Require(ReferenceEquals(QuietSession.Engine, engine), "A broken engine was silently replaced");
                    // A shutdown that cannot be written fails the stop, which still releases the engine.
                    engine.Broken = false;
                    engine.Input!.Dispose();
                    DeliveryCmdletCases.Expect(runspace, "", "Stop-QuietEngine");
                    Require(QuietSession.Engine is null, "A failed stop kept the engine");
                }
                finally { DeliveryCmdletCases.Script(runspace, "Stop-QuietEngine"); }
                Require(QuietSession.Engine is null, "Stop left the process engine registered");
                return Task.CompletedTask;
            });

            await run("the engine cmdlets report an unknown hosting mode with its stable code", () =>
            {
                values["engine.hosting"] = "Elsewhere";
                DeliveryCmdletCases.Expect(runspace, "InvalidEngineMode", "Start-QuietEngine");
                DeliveryCmdletCases.Expect(runspace, "InvalidEngineMode", "Get-QuietEngine");
                DeliveryCmdletCases.Expect(runspace, "InvalidEngineMode", "Send-QuietRequest @{Action='hello'}");
                values["engine.ipcTimeoutSeconds"] = "not a number";
                try { DeliveryCmdletCases.Expect(runspace, "The input string", "Stop-QuietEngine; Start-QuietEngine"); }
                finally { values["engine.ipcTimeoutSeconds"] = 30.0; }
                Require(QuietSession.Engine is null, "A refused start registered an engine");
                return Task.CompletedTask;
            });
        }
        finally
        {
            try { EngineLifecycle.Stop(1); } catch (Exception) { QuietSession.Engine = null; }
            values["engine.hosting"] = hosting;
            values["telemetry.database"] = database;
            try { Directory.Delete(directory, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
