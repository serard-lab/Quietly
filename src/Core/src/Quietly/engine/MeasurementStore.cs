using System.Text.Json;
using System.Threading.Channels;
using System.Runtime.ExceptionServices;
using Quietly.Storage;

namespace Quietly;

/// <summary>Serializes SQLite access on a private worker; records counters, never business objects.</summary>
internal sealed partial class MeasurementStore : IAsyncDisposable
{
    /// <summary>Native work contract used by the isolated runtime.</summary>
    private readonly Channel<Func<Task>> work = Channel.CreateBounded<Func<Task>>(64);
    /// <summary>Native worker contract used by the isolated runtime.</summary>
    private readonly Task worker;
    /// <summary>Native path contract used by the isolated runtime.</summary>
    private readonly string path;
    /// <summary>Creates the writer on its serialized worker; injectable for lifecycle assertions.</summary>
    private readonly Func<string, Database> openWriter;
    /// <summary>Connection used only by worker-owned write operations.</summary>
    private Database? writer;
    /// <summary>A failed initialization is reported by later saves without an implicit retry.</summary>
    private ExceptionDispatchInfo? initializationError;
    /// <summary>Serializes the single optional preparation request.</summary>
    private readonly object preparationGate = new();
    /// <summary>True once preparation was accepted by the bounded worker queue.</summary>
    private bool preparationQueued;
    /// <summary>Constant invocation upsert, prepared once per writer connection.</summary>
    private const string InvocationInsert = "INSERT INTO quiet2_events(id,kind,timestamp_ms,parent_id,root_id,session_id,context,role,command,outcome,payload) VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload,outcome=excluded.outcome";
    /// <summary>Constant idempotent delivery insert.</summary>
    private const string DeliveryInsert = "INSERT INTO quiet2_events(id,kind,timestamp_ms,parent_id,root_id,session_id,context,role,command,outcome,payload) VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING";
    /// <summary>Reads the original delivery identity before accepting a repeated delivery.</summary>
    private const string DeliverySelect = "SELECT kind,payload FROM quiet2_events WHERE id=?";
    /// <summary>Stores one exact token measurement.</summary>
    private const string TokenInsert = "INSERT INTO quiet2_delivery_tokens(delivery_id,token_profile,token_version,output_tokens) VALUES(?,?,?,?) ON CONFLICT(delivery_id,token_profile,token_version) DO NOTHING";
    /// <summary>Checks the existing value when a token identity already exists.</summary>
    private const string TokenSelect = "SELECT output_tokens FROM quiet2_delivery_tokens WHERE delivery_id=? AND token_profile=? AND token_version=?";

    /// <summary>Initializes the worker without creating a database until an operation requests it.</summary>
    /// <param name="path">Explicit filesystem location.</param>
    /// <param name="openWriter">Optional connection factory; executed only by the writer worker.</param>
    internal MeasurementStore(string path, Func<string, Database>? openWriter = null)
    {
        this.path = path;
        // Stryker disable once Boolean : reusing statements changes no result, only how often they are compiled
        this.openWriter = openWriter ?? (value => new Database(value, true, cacheStatements: true));
        worker = Task.Run(async () => {
            try { await foreach (var item in work.Reader.ReadAllAsync()) await item(); }
            finally { writer?.Dispose(); }
        });
    }

    /// <summary>Queues one best-effort preparation without waiting for disk access or retaining an unobserved faulted task.</summary>
    internal void BeginPreparation()
    {
        lock (preparationGate)
        {
            if (preparationQueued) return;
            preparationQueued = work.Writer.TryWrite(async () => {
                try { using var lease = await MeasurementWriteGate.EnterAsync(path); _ = Writer(); }
                catch (Exception) { /* Writer retains the initialization error for the next save. */ }
            });
        }
    }

    /// <summary>Opens, initializes and prepares one writer; called exclusively on the serialized worker.</summary>
    private Database Writer()
    {
        initializationError?.Throw();
        if (writer is not null) return writer;
        Database? candidate = null;
        try
        {
            candidate = openWriter(path);
            candidate.Execute("CREATE TABLE IF NOT EXISTS quiet2_delivery_tokens(delivery_id TEXT NOT NULL,token_profile TEXT NOT NULL,token_version TEXT NOT NULL,output_tokens INTEGER NOT NULL CHECK(output_tokens>=0),PRIMARY KEY(delivery_id,token_profile,token_version))", []);
            foreach (string sql in new[] { InvocationInsert, DeliveryInsert, DeliverySelect, TokenInsert, TokenSelect })
                candidate.PrepareStatement(sql);
            writer = candidate;
            return writer;
        }
        catch (Exception error)
        {
            candidate?.Dispose();
            initializationError = ExceptionDispatchInfo.Capture(error);
            throw;
        }
    }

    /// <summary>Executes one database operation without concurrent connection use.</summary>
    /// <param name="operation">One serialized database operation.</param>
    /// <param name="write">Coordinates initialization and writes with other stores targeting the same file.</param>
    /// <param name="timer">Optional diagnostic counters of this save, never persisted.</param>
    private async Task<T> ExecuteAsync<T>(Func<T> operation, bool write = false, MeasurementSaveTimer? timer = null)
    {
        var result = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        await work.Writer.WriteAsync(async () => {
            if (timer is not null) timer.QueueWaitMs = System.Diagnostics.Stopwatch.GetElapsedTime(timer.Enqueued).TotalMilliseconds;
            try
            {
                T value;
                long gateStarted = System.Diagnostics.Stopwatch.GetTimestamp();
                using (var lease = write ? await MeasurementWriteGate.EnterAsync(path) : null)
                {
                    if (timer is not null) timer.WriteGateWaitMs = System.Diagnostics.Stopwatch.GetElapsedTime(gateStarted).TotalMilliseconds;
                    value = operation();
                }
                result.SetResult(value);
            }
            catch (Exception error) { result.SetException(error); }
        });
        return await result.Task;
    }

    /// <summary>Persists whitelisted metadata. Payloads, callback text and business values are forbidden.</summary>
    /// <param name="metadata">Control or counter metadata, never business data.</param>
/// <param name="kind">Metadata record kind.</param>
    internal Task SaveAsync(JsonElement metadata, string kind) => SaveValidatedAsync(() => MeasurementModels.Validate(metadata, kind), kind);

    /// <summary>Persists typed telemetry without transport serialization; storage JSON remains explicit.</summary>
    /// <param name="metadata">Closed counter record.</param>
    /// <param name="kind">Invocation or delivery.</param>
    internal Task SaveAsync(MeasurementRecord metadata, string kind) => SaveValidatedAsync(() => MeasurementModels.Validate(metadata, kind), kind);

    /// <summary>Measures one save using the same persistence path as an ordinary save.</summary>
    /// <param name="metadata">Closed metadata, never business Data.</param>
    /// <param name="kind">Invocation or delivery.</param>
    internal Task<MeasurementSaveTimings?> MeasureSaveAsync(MeasurementRecord metadata, string kind) => SaveValidatedAsync(() => MeasurementModels.Validate(metadata, kind), kind, new MeasurementSaveTimer());

    /// <summary>Measures the isolated-host metadata path without changing its JSON validation.</summary>
    /// <param name="metadata">Closed wire metadata.</param>
    /// <param name="kind">Invocation or delivery.</param>
    internal Task<MeasurementSaveTimings?> MeasureSaveAsync(JsonElement metadata, string kind) => SaveValidatedAsync(() => MeasurementModels.Validate(metadata, kind), kind, new MeasurementSaveTimer());

    /// <summary>Validates once on the worker, then stores only the approved representation.</summary>
    /// <param name="validate">Closed validation operation, not caller business code.</param>
    /// <param name="kind">Storage kind.</param>
    /// <param name="timer">Optional explicit phase measurement.</param>
    private Task<MeasurementSaveTimings?> SaveValidatedAsync(Func<JsonElement> validate, string kind, MeasurementSaveTimer? timer = null) => ExecuteAsync<MeasurementSaveTimings?>(() =>
    {
        long started = System.Diagnostics.Stopwatch.GetTimestamp();
        var metadata = validate();
        if (System.Text.Encoding.UTF8.GetByteCount(metadata.GetRawText()) > Protocol.HeaderLimit - 4096) throw new InvalidDataException("MeasurementRowTooLarge");
        if (timer is not null) timer.ValidationMs = System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds;
        // Reads one nullable scalar metadata field, never business Data; validation writes every declared property, null included.
        string? Value(string name) => metadata.GetProperty(name).GetString();
        string id = kind == "delivery" ? Value("DeliveryId")! : Value("InvocationId")!;
        if (timer is not null) { timer.WriterAlreadyPrepared = writer is not null; started = System.Diagnostics.Stopwatch.GetTimestamp(); }
        var database = Writer();
        if (timer is not null) { timer.WriterPreparationMs = System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds; started = System.Diagnostics.Stopwatch.GetTimestamp(); }
        if (kind == "delivery") {
            var record = metadata.Deserialize<MeasurementRecord>()!;
            database.Execute("BEGIN IMMEDIATE", []);
            try {
                database.Execute(DeliveryInsert,
                    [id, kind, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Value("ParentId")!, Value("RootId")!, Value("SessionId")!, Value("Context")!, Value("Role")!, Value("Command")!, Value("Outcome")!, metadata.GetRawText()]);
                var existing = database.Query(DeliverySelect, [id])[0];
                var original = MeasurementProjection.Read((string)existing["payload"]).Deserialize<MeasurementRecord>()!;
                if ((string)existing["kind"] != "delivery" || original.InvocationId != record.InvocationId || original.OutputBytes != record.OutputBytes || original.Format != record.Format) throw new InvalidDataException("DeliveryIdentityConflict");
                foreach (var token in record.TokenMeasurements ?? []) {
                    database.Execute(TokenInsert, [id, token.TokenProfile, token.TokenVersion, token.OutputTokens]);
                    var stored = database.Query(TokenSelect, [id, token.TokenProfile, token.TokenVersion])[0];
                    if ((long)stored["output_tokens"] != token.OutputTokens) throw new InvalidDataException("TokenMeasurementConflict");
                }
                database.Execute("COMMIT", []);
            } catch { database.TryRollback(); throw; }
            if (timer is not null) timer.SqliteWriteMs = System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds;
            return timer?.Snapshot();
        }
        database.Execute(InvocationInsert,
            [id, kind, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Value("ParentId")!, Value("RootId")!, Value("SessionId")!, Value("Context")!, Value("Role")!, Value("Command")!, Value("Outcome")!, metadata.GetRawText()]);
        if (timer is not null) timer.SqliteWriteMs = System.Diagnostics.Stopwatch.GetElapsedTime(started).TotalMilliseconds;
        return timer?.Snapshot();
    }, write: true, timer: timer);

    /// <summary>Scrubs legacy diagnostic content only following an explicit caller confirmation.</summary>
    /// <param name="confirmed">Required irreversible-operation confirmation.</param>
    internal Task<int> ScrubAsync(bool confirmed) => ExecuteAsync(() => {
        if (!confirmed) throw new InvalidOperationException("ExplicitPrivacyScrubConfirmationRequired");
        if (!File.Exists(path)) return 0;
        using var database = new Database(path, true);
        return MeasurementProjection.Scrub(database);
    }, write: true);

    /// <summary>Flushes accepted writes and closes the worker normally.</summary>
    public async ValueTask DisposeAsync() { work.Writer.TryComplete(); await worker; }
}
