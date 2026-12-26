using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Quietly.Storage;

namespace Quietly;

/// <summary>Shared engine dispatcher for the isolated server and the compatible in-process host.</summary>
internal sealed class EngineSession : IAsyncDisposable
{
    /// <summary>Serialized metadata store, independent of caller business values.</summary>
    private readonly MeasurementStore store;
    /// <summary>Session-owned terminal bridge.</summary>
    private readonly TerminalBridge terminalBridge = new();
    /// <summary>Owned native invocations, never raw captures.</summary>
    private readonly Dictionary<string, Invocation> invocations = new();
    /// <summary>Bounded number of unfinished aggregate group deliveries; no original events. Internal so a case can see a scan cancelled.</summary>
    internal readonly Dictionary<string, GainJob> GainReports = new();
    /// <summary>Verified module resource directory.</summary>
    private readonly string moduleRoot;
    /// <summary>Actual assembly digest.</summary>
    private readonly string assemblyHash;
    /// <summary>Source digest bound to this build.</summary>
    private readonly string sourceHash;
    /// <summary>Actual publication target.</summary>
    private readonly string buildRuntime;

    /// <summary>Initializes resources without starting a native command or creating a database.</summary>
    /// <param name="database">Explicit telemetry path.</param>
    /// <param name="moduleRoot">Verified module root.</param>
    /// <param name="assemblyHash">Digest of the loaded assembly.</param>
    /// <param name="sourceHash">Digest of its source inputs.</param>
    /// <param name="buildRuntime">Actual build target.</param>
    private EngineSession(string database, string moduleRoot, string assemblyHash, string sourceHash, string buildRuntime)
    {
        this.moduleRoot = moduleRoot; this.assemblyHash = assemblyHash; this.sourceHash = sourceHash; this.buildRuntime = buildRuntime;
        Database.NativeDirectory = Path.Combine(moduleRoot, "resources", "runtime", "runtimes", System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier, "native");
        store = new MeasurementStore(database);
    }

    /// <summary>Reads the identity beside the loaded assembly rather than the PowerShell executable.</summary>
    /// <param name="database">Explicit telemetry path.</param>
    /// <param name="moduleRoot">Verified module root.</param>
    internal static async Task<EngineSession> CreateAsync(string database, string moduleRoot)
    {
        string assembly = typeof(EngineSession).Assembly.Location;
        await using var input = File.OpenRead(assembly);
        string hash = Convert.ToHexString(await SHA256.HashDataAsync(input));
        using var build = JsonDocument.Parse(await File.ReadAllTextAsync(Path.Combine(Path.GetDirectoryName(assembly)!, "build-manifest.json"), Encoding.UTF8));
        var root = build.RootElement;
        return new EngineSession(database, moduleRoot, hash, root.GetProperty("SourceSHA256").GetString()!, BuildRuntime(root));
    }

    /// <summary>The publication target a build manifest records; a manifest without one is portable.</summary>
    /// <param name="manifest">Root of the build manifest beside the engine assembly.</param>
    internal static string BuildRuntime(JsonElement manifest) => manifest.TryGetProperty("RuntimeIdentifier", out var rid) ? rid.GetString()! : "portable";

    /// <summary>Dispatches metadata and transient bytes; business objects never cross this boundary.</summary>
    /// <param name="request">Control metadata.</param>
    /// <param name="input">Transient native input.</param>
    internal async Task<(object? Data, byte[]? Payload)> ExecuteAsync(JsonElement request, byte[] input)
    {
        object? data = null; byte[]? payload = null;
        string action = request.GetProperty("Action").GetString()!;
        // Only the native actions name an invocation; a missing one fails like an unknown one.
        string InvocationId() => request.GetProperty("InvocationId").GetString()!;
        switch (action)
        {
            case "hello": data = Information(); break;
            case "allocations": data = ProcessAllocationSnapshot.Capture(request.GetProperty("Precise").GetBoolean()); break;
            case "start": data = await StartAsync(InvocationRequest.Parse(request)); break;
            case "next":
                (data, payload) = await ReadAsync(InvocationId()); break;
            case "input": data = await ControlAsync(LocalControl.Input, InvocationId(), input); break;
            case "eof": data = await ControlAsync(LocalControl.Eof, InvocationId(), input); break;
            case "cancel": data = await ControlAsync(LocalControl.Cancel, InvocationId(), input); break;
            case "exit": data = await ControlAsync(LocalControl.Exit, InvocationId(), input, exitCode: request.GetProperty("ExitCode").GetInt32()); break;
            case "resize": data = await ControlAsync(LocalControl.Resize, InvocationId(), input, request.GetProperty("Columns").GetInt32(), request.GetProperty("Rows").GetInt32()); break;
            case "release": data = await ControlAsync(LocalControl.Release, InvocationId(), input); break;
            case "save":
                if (request.TryGetProperty("MeasurePhases", out var measured) && measured.GetBoolean())
                    data = await store.MeasureSaveAsync(request.GetProperty("Metadata"), request.GetProperty("Kind").GetString()!);
                else await store.SaveAsync(request.GetProperty("Metadata"), request.GetProperty("Kind").GetString()!);
                break;
            case "query": data = await store.QueryAsync(request); break;
            case "gain": data = await StartGainAsync(GainSelection.Parse(request)); break;
            case "gain-poll": data = await ReadGainAsync(request.GetProperty("ReportId").GetString()!, 0); break;
            case "gain-next": data = await ReadGainAsync(request.GetProperty("ReportId").GetString()!, request.GetProperty("After").GetInt32()); break;
            case "gain-release": ReleaseGain(request.GetProperty("ReportId").GetString()!); break;
            case "scrub": data = new { ChangedEvents = await store.ScrubAsync(request.TryGetProperty("Confirmed", out var confirmation) && confirmation.GetBoolean()) }; break;
            case "shutdown": break;
            default: throw new InvalidDataException("UnknownAction");
        }

        return (data, payload);
    }

    /// <summary>Returns fixed engine identity without transport serialization.</summary>
    private object Information() => new { ProtocolVersion = ProtocolSpecification.Version, Runtime = System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription, TargetFramework = System.Reflection.CustomAttributeExtensions.GetCustomAttribute<System.Runtime.Versioning.TargetFrameworkAttribute>(typeof(EngineSession).Assembly)!.FrameworkName, ProcessId = Environment.ProcessId, RuntimeIdentifier = System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier, BuildRuntimeIdentifier = buildRuntime, BlockSize = Protocol.BlockSize, QueueBlocks = ProtocolSpecification.QueueBlocks, AssemblySHA256 = assemblyHash, SourceSHA256 = sourceHash, Capture = false };

    /// <summary>Validates and starts exactly one owned native operation in either host.</summary>
    /// <param name="request">Detached start options, already validated by InvocationRequest.Parse or LocalMetadataRequest.</param>
    private async Task<object> StartAsync(InvocationRequest request)
    {
        if (invocations.ContainsKey(request.Id)) throw new InvalidOperationException("DuplicateInvocation");
        // Stryker disable once all : Windows serves a terminal through ConPTY and never fetches the Unix bridge, so only a Unix host can tell these apart
        string bridge = request.Transport == "Pty" && !OperatingSystem.IsWindows() ? await terminalBridge.GetAsync(moduleRoot) : "";
        var invocation = await Invocation.StartAsync(request, new ProcessChannelFactory(bridge));
        invocations.Add(request.Id, invocation);
        if (request.PrepareMeasurements) store.BeginPreparation();
        return new { invocation.ProcessId };
    }

    /// <summary>Starts a bounded aggregate job using detached typed filters.</summary>
    /// <param name="selection">Closed report selection.</param>
    private async Task<object> StartGainAsync(GainSelection selection)
    {
        if (GainReports.Count >= 8) throw new InvalidOperationException("GainReportCapacityExceeded");
        string id = Guid.NewGuid().ToString("N");
        GainReports.Add(id, new GainJob(store, selection));
        return await ReadGainAsync(id, 0);
    }

    /// <summary>Dispatches closed integrated metadata using the same operations as the wire server.</summary>
    /// <param name="request">Detached metadata, never caller business values.</param>
    internal async Task<object?> MetadataAsync(LocalMetadataRequest request)
    {
        switch (request.Action)
        {
            case "hello": return Information();
            case "allocations": return ProcessAllocationSnapshot.Capture(request.Precise);
            case "start": return await StartAsync(request.Start!);
            case "save":
                if (request.MeasurePhases) return await store.MeasureSaveAsync(request.Measurement!, request.Kind!);
                await store.SaveAsync(request.Measurement!, request.Kind!); return null;
            case "gain": return await StartGainAsync(request.Selection!);
            case "gain-poll": return await ReadGainAsync(request.ReportId!, 0);
            case "gain-next": return await ReadGainAsync(request.ReportId!, request.After);
            case "gain-release": ReleaseGain(request.ReportId!); return null;
            case "scrub": return new { ChangedEvents = await store.ScrubAsync(request.Confirmed) };
            case "shutdown": return null;
            default: throw new InvalidDataException("UnknownMetadataAction");
        }
    }

    /// <summary>Applies the same bounded input and lifecycle transition in either host.</summary>
    /// <param name="control">Closed lifecycle operation, excluding startup and telemetry.</param>
    /// <param name="invocationId">Owned invocation identity.</param>
    /// <param name="input">One transient input block; accepted blocks remain owned by the writer.</param>
    /// <param name="columns">Terminal width for Resize.</param>
    /// <param name="rows">Terminal height for Resize.</param>
    /// <param name="exitCode">Caller-supplied status for Exit.</param>
    internal async Task<object?> ControlAsync(LocalControl control, string invocationId, byte[] input, int columns = 0, int rows = 0, int exitCode = 0)
    {
        var native = invocations[invocationId];
        switch (control)
        {
            case LocalControl.Input: { bool accepted = native.TryWrite(input); return new { Accepted = accepted, Closed = !accepted && native.InputClosed }; }
            case LocalControl.Eof: native.CompleteInput(); break;
            case LocalControl.Cancel: native.Cancel(); break;
            case LocalControl.Exit: native.Exit(exitCode); break;
            case LocalControl.Resize: native.Resize(columns, rows); break;
            case LocalControl.Release: await native.DisposeAsync(); invocations.Remove(invocationId); break;
            default: throw new ArgumentOutOfRangeException(nameof(control));
        }
        return null;
    }

    /// <summary>Reads one native block using the same state transition for both hosts.</summary>
    /// <param name="invocationId">Owned invocation identity.</param>
    internal async Task<(object Data, byte[]? Payload)> ReadAsync(string invocationId)
    {
        var native = invocations[invocationId];
        // Completion is read before the queue: it ends only after the readers queued their last block, so an empty read
        // that follows it is final. Read after the queue, a process ending in between would hide its last blocks.
        bool completed = native.IsCompleted;
        var block = await native.NextAsync();
        return (new { Stream = block?.Stream, Completed = completed && block == null, Execution = native.Snapshot() }, block?.Bytes);
    }

    /// <summary>Returns a progress heartbeat or a bounded aggregate page within one short exchange.</summary>
    /// <param name="id">Owned aggregate job identity.</param>
    /// <param name="offset">Next group offset after aggregation completes.</param>
    private async Task<object> ReadGainAsync(string id, int offset)
    {
        var job = GainReports[id];
        try
        {
            if (!job.Task.IsCompleted && await Task.WhenAny(job.Task, Task.Delay(20)) != job.Task)
                return new { Pending = true, ReportId = id };
            var report = await job.Task;
            // Stryker disable once Arithmetic : 128 groups with keys of at most 256 characters stay far below either budget under the shipped 1 MiB header; GainPage is tested with small budgets directly
            object page = GainPage(report, id, offset, Protocol.HeaderLimit / 2, out bool complete);
            if (complete) ReleaseGain(id);
            return page;
        }
        catch { ReleaseGain(id); throw; }
    }

    /// <summary>Releases completed reports and cooperatively cancels abandoned database scans.</summary>
    /// <param name="id">Session-local report identity.</param>
    private void ReleaseGain(string id) { if (GainReports.Remove(id, out var job)) job.Dispose(); }

    /// <summary>Owns one background metadata scan without retaining event payloads.</summary>
    internal sealed class GainJob : IDisposable
    {
        /// <summary>Cancellation for an abandoned scan.</summary>
        internal readonly CancellationTokenSource Cancellation = new();
        /// <summary>Final aggregate, with no original telemetry rows.</summary>
        internal Task<GainReport> Task { get; }
        /// <summary>Starts a scan on the existing SQLite worker.</summary>
        /// <param name="store">Session measurement store.</param>
        /// <param name="request">Detached filters whose lifetime is independent of any transport packet.</param>
        internal GainJob(MeasurementStore store, GainSelection request) => Task = store.GainAsync(request, Cancellation.Token);
        /// <summary>Cancels the scan and observes faults even when the caller has disconnected.</summary>
        public void Dispose()
        {
            Cancellation.Cancel();
            // Stryker disable once Statement : a source with no timer holds no resource, so its disposal changes nothing a caller can see
            Cancellation.Dispose();
            // Reading the exception of a scan nobody awaits any more keeps it from reaching the unobserved-task handler.
            _ = Task.ContinueWith(static task => { _ = task.Exception; }, TaskContinuationOptions.ExecuteSynchronously);
        }
    }
    /// <summary>Bounds aggregate groups by row count and encoded bytes, without truncating the report.</summary>
    /// <param name="report">Completed safe counters and groups.</param>
    /// <param name="id">Session-local report identity.</param>
    /// <param name="offset">Next group offset, not a database event cursor.</param>
    /// <param name="budget">Encoded bytes one page may hold, including a 4096-byte envelope.</param>
    /// <param name="complete">Whether no additional group page remains.</param>
    internal static object GainPage(GainReport report, string id, int offset, int budget, out bool complete)
    {
        if (offset < 0 || offset > report.Groups.Length) throw new InvalidDataException("InvalidGainGroupCursor");
        var groups = new List<GainGroup>(); int bytes = 4096;
        for (int i = offset; i < report.Groups.Length && groups.Count < 128; i++)
        {
            int size = JsonSerializer.SerializeToUtf8Bytes(report.Groups[i]).Length + 1;
            if (size > budget - 4096) throw new InvalidDataException("GainGroupTooLarge");
            if (bytes + size > budget) break;
            groups.Add(report.Groups[i]); bytes += size;
        }
        int after = offset + groups.Count; complete = after == report.Groups.Length;
        return new { Report = report.Summary, Groups = groups.ToArray(), GroupsComplete = complete, ReportId = complete ? null : id, After = complete ? (int?)null : after };
    }
    /// <summary>Cancels owned children and flushes all accepted telemetry writes.</summary>
    public async ValueTask DisposeAsync()
    {
        var steps = new List<Func<ValueTask>>();
        foreach (var invocation in invocations.Values) steps.Add(invocation.DisposeAsync);
        foreach (var job in GainReports.Values) steps.Add(() => { job.Dispose(); return ValueTask.CompletedTask; });
        // Stryker disable once Statement : the bridge creates its directory only on Unix, so on Windows its release has nothing to remove
        steps.Add(terminalBridge.DisposeAsync);
        steps.Add(store.DisposeAsync);
        await ReleaseAllAsync(steps);
    }

    /// <summary>Runs every release step even when an earlier one fails, then rethrows the failures together.</summary>
    /// <param name="steps">Release of each owner, in order.</param>
    internal static async Task ReleaseAllAsync(IEnumerable<Func<ValueTask>> steps)
    {
        var failures = new List<Exception>();
        foreach (var step in steps)
        {
            try { await step(); } catch (Exception exception) { failures.Add(exception); }
        }
        if (failures.Count > 1) throw new AggregateException(failures);
        if (failures.Count == 1) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(failures[0]).Throw();
    }
}
