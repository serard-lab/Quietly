using System.Buffers.Binary;
using System.Text.Json;
using Quietly;

/// <summary>Independent protocol and SQLite assertions, distributed with the companion only.</summary>
internal static class Program
{
    /// <summary>Verifies framing, error boundaries and concurrent metadata persistence.</summary>
    /// <param name="arguments">Exact invocation arguments without shell expansion.</param>
    private static async Task<int> Main(string[] arguments)
    {
        if (arguments.Length >= 2 && arguments[0] == EngineDiagnosticsCases.StubArgument) return await EngineDiagnosticsCases.StubAsync(arguments[1], arguments[2..]);
        return await RunAsync(arguments, Console.Out);
    }

    /// <summary>Runs, or lists, the cases of one mode in this process and writes the one-line JSON summary.</summary>
    /// <param name="arguments">Runner arguments: the native directory, a mode switch and its inputs, then the options.</param>
    /// <param name="output">Receives the summary line; the console for the runner, a buffer for an in-process adapter.</param>
    /// <returns>0 when no selected case failed, 1 otherwise.</returns>
    internal static async Task<int> RunAsync(string[] arguments, TextWriter output)
    {
        // Development-only selection: --case <wildcard> (partial run) and --stop-on-first-failure (incomplete run).
        // The unfiltered run remains the pre-commit gate; the summary reports Partial/Stopped so it is never mistaken for it.
        // --list names the selected cases without running them: the summary is partial and passes none.
        // --progress names each case on standard error before it runs, so a run stopped by its deadline still tells where.
        string? casePattern = null; bool stopOnFirstFailure = false, list = false, progress = false;
        var positional = new List<string>();
        for (int index = 0; index < arguments.Length; index++)
        {
            if (arguments[index] == "--case" && index + 1 < arguments.Length) casePattern = arguments[++index];
            else if (arguments[index] == "--stop-on-first-failure") stopOnFirstFailure = true;
            else if (arguments[index] == "--list") list = true;
            else if (arguments[index] == "--progress") progress = true;
            else positional.Add(arguments[index]);
        }
        arguments = positional.ToArray();
        var caseFilter = casePattern is null ? null : new System.Text.RegularExpressions.Regex("^" + System.Text.RegularExpressions.Regex.Escape(casePattern).Replace("\\*", ".*").Replace("\\?", ".") + "$", System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.CultureInvariant);
        int skipped = 0; string? stoppedAt = null;
        if (arguments.Length != 0) Quietly.Storage.Database.NativeDirectory = arguments[0];
        var results = new List<object>(); int passed = 0, failed = 0;
        int WriteSummary()
        {
            output.WriteLine(JsonSerializer.Serialize(new { Passed = passed, Failed = failed, Partial = caseFilter is not null || list, Incomplete = stoppedAt is not null, StoppedAt = stoppedAt, Skipped = skipped, Cases = results }));
            return failed == 0 ? 0 : 1;
        }
        // Each assertion is independent; a fixture failure remains a failing case.
        async Task Case(string name, Func<Task> assertion)
        {
            if (stoppedAt is not null || (caseFilter is not null && !caseFilter.IsMatch(name))) { skipped++; return; }
            if (list) { results.Add(new { Name = name, State = "Listed" }); return; }
            if (progress) await Console.Error.WriteLineAsync("Case: " + name);
            long started = System.Diagnostics.Stopwatch.GetTimestamp();
            try { await assertion(); passed++; results.Add(new { Name = name, State = "Passed", Milliseconds = (long)System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds }); }
            catch (Exception error) { failed++; results.Add(new { Name = name, State = "Failed", Error = error.Message, Milliseconds = (long)System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds }); if (stopOnFirstFailure) stoppedAt = name; }
        }
        if (arguments.Contains("--configuration-delivery-only"))
        {
            await ConfigurationDeliveryCases.RunAsync(Case, arguments[2]);
            await ConfigurationSchemaCases.RunAsync(Case);
            await ConfigurationSchemaCases.RunRoundTripAsync(Case, arguments[2]);
            // The YAML library sits at <module root>/resources/yaml/YamlDotNet.dll.
            string moduleRoot = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(arguments[2])!, "..", ".."));
            await ConfigurationCmdletCases.RunAsync(Case, moduleRoot);
            await DeliveryCmdletCases.RunAsync(Case, moduleRoot);
            await UiRendererCases.RunAsync(Case);
            await QuietProjectionCases.RunAsync(Case);
            await RecallCmdletCases.RunAsync(Case);
            await EngineCmdletCases.RunAsync(Case, moduleRoot);
            await SqlitePersistenceCases.RunAsync(Case);
            return WriteSummary();
        }
        if (arguments.Contains("--recall-only"))
        {
            await RecallCases.RunAsync(Case);
            await RecallZipCases.RunAsync(Case);
            await RecallJournalCases.RunAsync(Case);
            await RuntimeCases.RunAsync(Case);
            return WriteSummary();
        }
        await Case("compiled records preserve every byte at every fragment boundary", () =>
        {
            byte[] bytes = [0, 195, 169, 255, 0, 0, 120];
            for (int split = 0; split <= bytes.Length; split++)
            {
                using var framer = new ByteRecordFramer(0, 3);
                var records = Bounded(framer.Push(bytes[..split])).Concat(Bounded(framer.Push(bytes[split..]))).ToArray();
                Require(records.Length == 3 && records[0].Length == 0 && records[1].SequenceEqual(new byte[] { 195, 169, 255 }) && records[2].Length == 0, "Empty or fragmented binary record changed");
                Require(framer.Finish()!.SequenceEqual(new byte[] { 120 }) && framer.Finish() == null, "Final record repeated or lost");
            }
            return Task.CompletedTask;
        });
        await Case("compiled framing bounds terminated and unfinished records", () =>
        {
            foreach (byte[] block in new byte[][] { [1, 2, 3, 4], [1, 2, 3, 4, 0] })
            {
                using var framer = new ByteRecordFramer(0, 3);
                try { _ = Bounded(framer.Push(block)); throw new Exception("Oversized record accepted"); }
                catch (InvalidDataException error) when (error.Message == "GitRecordTooLarge") { }
            }
            using var fragmented = new ByteRecordFramer(0, 3);
            _ = Bounded(fragmented.Push([1, 2]));
            try { _ = Bounded(fragmented.Push([3, 4])); throw new Exception("Oversized fragmented record accepted"); }
            catch (InvalidDataException error) when (error.Message == "GitRecordTooLarge") { }
            return Task.CompletedTask;
        });
        await Case("New-QuietByteRecordFramer builds a framer with its defaults or its parameters", () =>
        {
            var state = System.Management.Automation.Runspaces.InitialSessionState.CreateDefault2();
            state.Commands.Add(new System.Management.Automation.Runspaces.SessionStateCmdletEntry("New-QuietByteRecordFramer", typeof(Quietly.Cmdlets.NewQuietByteRecordFramerCommand), null));
            using var runspace = System.Management.Automation.Runspaces.RunspaceFactory.CreateRunspace(state);
            runspace.Open();
            ByteRecordFramer Create(params (string Name, object Value)[] parameters)
            {
                using var shell = System.Management.Automation.PowerShell.Create(runspace);
                shell.AddCommand("New-QuietByteRecordFramer");
                foreach (var (name, value) in parameters) shell.AddParameter(name, value);
                return (ByteRecordFramer)shell.Invoke().Single().BaseObject;
            }
            using var defaults = Create();
            var lines = Bounded(defaults.Push("a\nbc\n"u8.ToArray()));
            Require(lines.Length == 2 && lines[0].SequenceEqual("a"u8.ToArray()) && lines[1].SequenceEqual("bc"u8.ToArray()), "The default framer does not split on LF");
            _ = Bounded(defaults.Push(new byte[1048576]));
            try { _ = Bounded(defaults.Push([0])); throw new Exception("The default framer exceeded 1 MiB"); }
            catch (InvalidDataException error) when (error.Message == "GitRecordTooLarge") { }
            using var custom = Create(("Delimiter", (byte)0), ("MaxRecordBytes", 2));
            var records = Bounded(custom.Push([1, 2, 0, 10, 0]));
            Require(records.Length == 2 && records[0].SequenceEqual(new byte[] { 1, 2 }) && records[1].SequenceEqual(new byte[] { 10 }), "The parameters were not applied");
            try { _ = Create(("MaxRecordBytes", 0)); throw new Exception("A zero record bound was accepted"); }
            catch (System.Management.Automation.ParameterBindingException) { }
            return Task.CompletedTask;
        });
        await Case("compiled framing needs a record of one byte at least", () =>
        {
            try { using var empty = new ByteRecordFramer(0, 0); throw new Exception("A zero record bound was accepted"); }
            catch (ArgumentOutOfRangeException error) when (error.ParamName == "maximum") { }
            using var single = new ByteRecordFramer(0, 1);
            var records = Bounded(single.Push([7, 0]));
            Require(records.Length == 1 && records[0].SequenceEqual(new byte[] { 7 }), "A one-byte record was refused");
            return Task.CompletedTask;
        });
        await Case("binary frame identity", async () =>
        {
            var memory = new MemoryStream(); var writer = new Protocol(Stream.Null, memory);
            byte[] bytes = Enumerable.Range(0, 256).Select(x => (byte)x).ToArray();
            await writer.WriteAsync(new { Version = 1, RequestId = "known", Action = "input" }, bytes, CancellationToken.None);
            memory.Position = 0; var packet = await new Protocol(memory, Stream.Null).ReadAsync(CancellationToken.None);
            Require(packet != null && packet.Payload.SequenceEqual(bytes), "Binary frame changed bytes");
        });
        await Case("oversized header rejected before allocation", async () =>
        {
            byte[] lengths = new byte[8]; BinaryPrimitives.WriteInt32LittleEndian(lengths, Protocol.HeaderLimit + 1);
            try { await new Protocol(new MemoryStream(lengths), Stream.Null).ReadAsync(CancellationToken.None); throw new Exception("Oversized header accepted"); }
            catch (InvalidDataException) { }
        });
        await Case("truncated frame rejected", async () =>
        {
            byte[] lengths = new byte[8]; BinaryPrimitives.WriteInt32LittleEndian(lengths, 12);
            try { await new Protocol(new MemoryStream(lengths), Stream.Null).ReadAsync(CancellationToken.None); throw new Exception("Truncated frame accepted"); }
            catch (EndOfStreamException) { }
        });
        await Case("a frame of another protocol version is refused", async () =>
        {
            var memory = new MemoryStream();
            await new Protocol(Stream.Null, memory).WriteAsync(new { Version = ProtocolSpecification.Version + 1, RequestId = "future" }, null, CancellationToken.None);
            memory.Position = 0;
            try { await new Protocol(memory, Stream.Null).ReadAsync(CancellationToken.None); throw new Exception("A frame of another version was accepted"); }
            catch (InvalidDataException error) when (error.Message == "ProtocolVersionMismatch") { }
        });
        await Case("responses without a payload carry an empty block and oversized responses are refused before writing", async () =>
        {
            var memory = new MemoryStream();
            await new Protocol(Stream.Null, memory).WriteAsync(new { Version = ProtocolSpecification.Version, RequestId = "empty" }, null, CancellationToken.None);
            memory.Position = 0;
            var packet = await new Protocol(memory, Stream.Null).ReadAsync(CancellationToken.None);
            Require(packet != null && packet.Payload.Length == 0, "A missing payload was not an empty block");
            var boundary = new MemoryStream();
            await new Protocol(Stream.Null, boundary).WriteAsync(new { Version = ProtocolSpecification.Version }, new byte[Protocol.BlockSize], CancellationToken.None);
            Require(boundary.Length == 8 + JsonSerializer.SerializeToUtf8Bytes(new { Version = ProtocolSpecification.Version }).Length + Protocol.BlockSize, "A full block was not written whole");
            string pad = new('h', Protocol.HeaderLimit - JsonSerializer.SerializeToUtf8Bytes(new { Pad = "" }).Length);
            var exact = new MemoryStream();
            await new Protocol(Stream.Null, exact).WriteAsync(new { Pad = pad }, null, CancellationToken.None);
            Require(exact.Length == 8 + Protocol.HeaderLimit, "A header at the limit was refused");
            foreach (var (metadata, payload) in new (object, byte[]?)[] { (new { Pad = pad + "h" }, null), (new { Version = ProtocolSpecification.Version }, new byte[Protocol.BlockSize + 1]) })
            {
                var refused = new MemoryStream();
                try { await new Protocol(Stream.Null, refused).WriteAsync(metadata, payload, CancellationToken.None); throw new Exception("An oversized response was written"); }
                catch (InvalidDataException error) when (error.Message == "ResponseTooLarge") { }
                Require(refused.Length == 0, "An oversized response wrote bytes");
            }
        });
        await Case("clean EOF distinguished from corruption", async () => Require(await new Protocol(Stream.Null, Stream.Null).ReadAsync(CancellationToken.None) == null, "EOF was not clean"));
        await Case("invalid timeout rejected before native launch", () =>
        {
            using var document = JsonDocument.Parse(JsonSerializer.Serialize(new { InvocationId = "invalid", FilePath = Path.Combine(Path.GetTempPath(), "must-not-launch-" + Guid.NewGuid().ToString("N")), ArgumentList = Array.Empty<string>(), WorkingDirectory = Path.GetTempPath(), Environment = new Dictionary<string, string>(), SuccessExitCodes = new[] { 0 }, Columns = 120, Rows = 40, Transport = "Pipe", TimeoutSeconds = 1e20, KeepInputOpen = false }));
            try { _ = InvocationRequest.Parse(document.RootElement); throw new Exception("Invalid timeout accepted"); }
            catch (ArgumentOutOfRangeException error) when (error.ParamName == "TimeoutSeconds") { }
            return Task.CompletedTask;
        });
        string directory = Path.Combine(Path.GetTempPath(), "quietly-store-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        await using var store = new MeasurementStore(Path.Combine(directory, "gains.sqlite"));
        if (arguments.Contains("--telemetry-only"))
        {
            await TelemetryCases.RunAsync(Case, store);
            await SqlitePersistenceCases.RunAsync(Case);
            return WriteSummary();
        }
        await SecondPassCases.RunAsync(Case, store, directory);
        await RecallCases.RunAsync(Case);
        await RecallZipCases.RunAsync(Case);
        await RecallJournalCases.RunAsync(Case);
        await TelemetryCases.RunAsync(Case, store);
        await SqlitePersistenceCases.RunAsync(Case);
        await CoreMigrationCases.RunAsync(Case, directory, Path.GetFullPath(Path.Combine(arguments[0], "../../../../..")));
        await InProcessEngineCases.RunAsync(Case, Path.GetFullPath(Path.Combine(arguments[0], "../../../../..")));
        await EngineClientCases.RunAsync(Case, Path.GetFullPath(Path.Combine(arguments[0], "../../../../..")));
        await EngineLifecycleCases.RunAsync(Case, Path.GetFullPath(Path.Combine(arguments[0], "../../../../..")));
        await FacadeOptionCases.RunAsync(Case);
        await PathIdentityCases.RunAsync(Case);
        await ProtocolDeadlineCases.RunAsync(Case);
        await ConfigurationYamlReaderCases.RunAsync(Case);
        await ResourceVerifierCases.RunAsync(Case);
        await MeasurementProjectionCases.RunAsync(Case);
        await MeasurementStoreCases.RunAsync(Case);
        await StorageBoundaryCases.RunAsync(Case);
        await GainAccumulatorCases.RunAsync(Case);
        await NativeRequestCases.RunAsync(Case);
        await ProcessChannelCases.RunAsync(Case, Path.GetFullPath(Path.Combine(arguments[0], "../../../../..")));
        await TerminalBridgeCases.RunAsync(Case);
        await TelemetryProjectionCases.RunAsync(Case);
        await MeasurementValidationCases.RunAsync(Case);
        await RecallValidationCases.RunAsync(Case);
        await RecallValidationCases.RunManifestAsync(Case);
        await InvocationUnitCases.RunAsync(Case);
        await RuntimeUnitCases.RunAsync(Case);
        await RecordLogCases.RunAsync(Case);
        await RedactionRegistryCases.RunAsync(Case);
        await RuntimeRedactionCases.RunAsync(Case);
        await InvocationFakeCases.RunAsync(Case);
        await EngineServerCases.RunAsync(Case, Path.GetFullPath(Path.Combine(arguments[0], "../../../../..")));
        await ProtocolClientCases.RunAsync(Case);
        await EngineDiagnosticsCases.RunAsync(Case);
        await ConfigurationSchemaCases.RunAsync(Case);
        await Case("available stdin wakes a backpressured caller without stdout", InputBackpressureCases.ReadyInputDoesNotWaitForOutputAsync);
        await Case("business data forbidden in SQLite metadata", async () =>
        {
            using var document = JsonDocument.Parse("{\"InvocationId\":\"forbidden\",\"Data\":{\"Secret\":\"must-not-be-stored\"}}");
            try { await store.SaveAsync(document.RootElement, "invocation"); throw new Exception("Business data accepted"); }
            catch (InvalidDataException) { }
        });
        await Case("concurrent writes are retained exactly once", async () =>
        {
            await Task.WhenAll(Enumerable.Range(0, 40).Select(async index =>
            {
                using var document = JsonDocument.Parse(JsonSerializer.Serialize(new { InvocationId = index.ToString(), RootId = index.ToString(), SessionId = "test", Context = "concurrent", Role = "Business", Command = "fixture", Outcome = "Success" }));
                await store.SaveAsync(document.RootElement, "invocation");
            }));
            using var query = JsonDocument.Parse(JsonSerializer.Serialize(new { From = 0L, To = DateTimeOffset.UtcNow.AddDays(1).ToUnixTimeMilliseconds(), Context = "concurrent" }));
            var actual = JsonSerializer.SerializeToElement(await store.QueryAsync(query.RootElement));
            Require(actual.GetProperty("Rows").GetArrayLength() == 40, "Concurrent row count mismatch");
        });
        await Case("nested business metadata and exception messages rejected", async () =>
        {
            foreach (string text in new[] { "{\"InvocationId\":\"nested\",\"Execution\":{\"Data\":{\"Secret\":\"synthetic\"}}}", "{\"InvocationId\":\"message\",\"Error\":[{\"Code\":\"Synthetic\",\"Message\":\"not-permitted\"}]}" }) {
                using var document = JsonDocument.Parse(text);
                try { await store.SaveAsync(document.RootElement, "invocation"); throw new Exception("Unsafe nested field accepted"); }
                catch (InvalidDataException) { }
            }
        });
        await Case("query pagination respects the protocol byte budget", async () =>
        {
            for (int index = 0; index < 180; index++) {
                using var document = JsonDocument.Parse(JsonSerializer.Serialize(new { InvocationId = "page-" + index, Context = "page-budget", Error = Enumerable.Range(0, 128).Select(n => new { Code = "SyntheticLongDiagnosticIdentifier_" + n, Phase = "Running" }).ToArray() }));
                await store.SaveAsync(document.RootElement, "invocation");
            }
            object? after = null; var ids = new HashSet<string>(); int pages = 0;
            while (true) {
                var request = JsonSerializer.SerializeToElement(new { From = 0L, To = DateTimeOffset.UtcNow.AddDays(1).ToUnixTimeMilliseconds(), Context = "page-budget", After = after });
                var response = JsonSerializer.SerializeToElement(await store.QueryAsync(request)); pages++;
                Require(JsonSerializer.SerializeToUtf8Bytes(response).Length < Protocol.HeaderLimit - 1024, "Page exceeds the wire budget");
                foreach (var row in response.GetProperty("Rows").EnumerateArray()) Require(ids.Add(row.GetProperty("InvocationId").GetString()!), "Pagination duplicated a row");
                if (response.GetProperty("Complete").GetBoolean()) break;
                after = response.GetProperty("After").Clone();
            }
            Require(ids.Count == 180 && pages > 1, "Pagination omitted events");
        });
        await Case("legacy privacy projection is read only and scrubbing requires explicit confirmation", async () =>
        {
            string legacyPath = Path.Combine(directory, "legacy.sqlite");
            const string original = "{\"InvocationId\":\"legacy\",\"Error\":{\"Code\":\"CallbackFailed\",\"Message\":\"synthetic-private-value\"},\"Execution\":{\"Data\":{\"Secret\":\"synthetic-private-value\"}}}";
            using (var database = new Quietly.Storage.Database(legacyPath, true))
                database.Execute("INSERT INTO quiet2_events(id,kind,timestamp_ms,payload) VALUES(?,?,?,?)", ["legacy", "invocation", 1L, original]);
            await using var legacyStore = new MeasurementStore(legacyPath);
            var query = JsonSerializer.SerializeToElement(new { From = 0L, To = 2L });
            string safe = JsonSerializer.Serialize(await legacyStore.QueryAsync(query));
            Require(!safe.Contains("synthetic-private-value") && safe.Contains("CallbackFailed"), "Projection leaked content or lost error identity");
            try { await legacyStore.ScrubAsync(false); throw new Exception("Unconfirmed scrub accepted"); }
            catch (InvalidOperationException error) when (error.Message == "ExplicitPrivacyScrubConfirmationRequired") { }
            using (var database = new Quietly.Storage.Database(legacyPath, false))
                Require((string)database.Query("SELECT payload FROM quiet2_events WHERE id=?", ["legacy"])[0]["payload"] == original, "Read or rejected scrub changed history");
            Require(await legacyStore.ScrubAsync(true) == 1, "Explicit scrub omitted the legacy row");
            using (var database = new Quietly.Storage.Database(legacyPath, false))
                Require(!((string)database.Query("SELECT payload FROM quiet2_events WHERE id=?", ["legacy"])[0]["payload"]).Contains("synthetic-private-value"), "Explicit scrub retained private content");
        });
        await Case("terminal bridge preserves a read-only installed module", async () =>
        {
            await using var bridge = new TerminalBridge();
            if (OperatingSystem.IsWindows()) {
                try { await bridge.GetAsync(directory); throw new Exception("Unix bridge accepted on Windows"); }
                catch (PlatformNotSupportedException) { }
                return;
            }
            string module = Path.Combine(directory, "read-only-module");
            string bundle = Path.Combine(module, "resources", "transport", System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier);
            Directory.CreateDirectory(bundle);
            string original = Path.Combine(bundle, "quietly-pty");
            byte[] known = [1, 2, 3, 4];
            await File.WriteAllBytesAsync(original, known);
            await File.WriteAllTextAsync(original + ".sha256", Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(known)), System.Text.Encoding.UTF8);
            File.SetUnixFileMode(original, UnixFileMode.UserRead);
            File.SetUnixFileMode(bundle, UnixFileMode.UserRead | UnixFileMode.UserExecute);
            string copy = await bridge.GetAsync(module);
            Require(copy != original && (await File.ReadAllBytesAsync(copy)).SequenceEqual(known), "Bridge copy changed executable bytes");
            Require(File.GetUnixFileMode(original) == UnixFileMode.UserRead, "Installed module permissions were changed");
            Require(File.GetUnixFileMode(copy) == (UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute), "Executable copy was not private");
            await bridge.DisposeAsync();
            Require(!File.Exists(copy), "Owned executable copy was retained");
        });
        foreach (bool hold in new[] { false, true }) await Case(hold ? "drain cancellation cannot claim EOF" : "finite process source is counted once", async () =>
        {
            var factory = new AuditProcessFactory { HoldOutput = hold };
            var request = new InvocationRequest("owned-fixture", "not-executed", [], Path.GetTempPath(), new System.Collections.Hashtable(), "Pipe", 120, 40, 5, 0.05, 1024, [0], false, null);
            await using var invocation = await Invocation.StartAsync(request, factory);
            var deadline = DateTimeOffset.UtcNow.AddSeconds(2);
            while (!invocation.IsCompleted) { await invocation.NextAsync(); Require(DateTimeOffset.UtcNow < deadline, "Drain deadline was not enforced"); }
            var snapshot = JsonSerializer.SerializeToElement(invocation.Snapshot());
            Require(factory.Creations == 1, "Process was retried");
            Require(snapshot.GetProperty("SourceComplete").GetBoolean() == !hold, "EOF certainty mismatch");
            Require(snapshot.GetProperty("StdoutBytesRead").GetInt64() == (hold ? 0 : 3), "Source byte count changed");
            if (hold) Require(snapshot.GetProperty("Error").GetString() == "OutputDrainInterrupted", "Interrupted drain lost its diagnostic code");
        });
        return WriteSummary();
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    /// <param name="condition">Expected true condition.</param>
    /// <param name="message">Failure description.</param>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }

    /// <summary>Takes at most sixteen records, so a framer that never ends fails its case instead of hanging it.</summary>
    /// <param name="records">Lazy records of one block.</param>
    private static byte[][] Bounded(IEnumerable<byte[]> records) => records.Take(16).ToArray();
}
