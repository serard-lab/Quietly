using System.Text.Json;
using Quietly.Storage;

namespace Quietly;

/// <summary>Reads bounded pages and aggregates reports on the same private worker.</summary>
internal sealed partial class MeasurementStore
{
    /// <summary>Reads bounded metadata by context/session/time without creating missing databases.</summary>
    /// <param name="request">Validated execution metadata, never the business object.</param>
    internal Task<object> QueryAsync(JsonElement request) => ExecuteAsync<object>(() =>
    {
        if (!File.Exists(path)) return new { Rows = Array.Empty<JsonElement>(), Complete = true };
        using var database = new Database(path, false);
        var (sql, values) = Select(request);
        const int pageRows = 128;
        int pageBytes = Protocol.HeaderLimit / 2;
        sql += " ORDER BY timestamp_ms,id LIMIT 129";
        var rows = database.Query(sql, values.ToArray());
        var selected = new List<JsonElement>(); int bytes = 1024; object? after = null;
        foreach (var row in rows) {
            // The row limit is the one a save enforces; the two separator bytes count only towards the page.
            string payload = (string)row["payload"]; int payloadBytes = System.Text.Encoding.UTF8.GetByteCount(payload), size = payloadBytes + 2;
            if (selected.Count >= pageRows || selected.Count > 0 && bytes + size > pageBytes) break;
            if (payloadBytes > Protocol.HeaderLimit - 4096) throw new InvalidDataException("MeasurementRowTooLarge");
            selected.Add(MeasurementProjection.Read(payload)); bytes += size;
            after = new { Timestamp = (long)row["timestamp_ms"], Id = (string)row["id"] };
        }
        bool complete = selected.Count == rows.Count;
        return new { Rows = selected.ToArray(), Complete = complete, After = complete ? null : after };
    });

    /// <summary>Builds the parameterized time/context/session/module selection used by both reports and pages.</summary>
    /// <param name="request">Control filters only.</param>
    private static (string Sql, List<object> Values) Select(JsonElement request)
    {
        var (sql, values) = Select(GainSelection.Parse(request));
        if (request.TryGetProperty("After", out var cursor) && cursor.ValueKind == JsonValueKind.Object) {
            sql += " AND (timestamp_ms>? OR (timestamp_ms=? AND id>?))";
            values.Add(cursor.GetProperty("Timestamp").GetInt64()); values.Add(cursor.GetProperty("Timestamp").GetInt64()); values.Add(cursor.GetProperty("Id").GetString()!);
        }
        return (sql, values);
    }

    /// <summary>Builds the same parameterized selection from typed report filters.</summary>
    /// <param name="request">Closed selection.</param>
    private static (string Sql, List<object> Values) Select(GainSelection request)
    {
        string sql = "SELECT id,timestamp_ms,payload FROM quiet2_events WHERE timestamp_ms>=? AND timestamp_ms<?";
        var values = new List<object> { request.From, request.To };
        if (request.Context != null) { sql += " AND context=?"; values.Add(request.Context); }
        if (request.Generic) sql += " AND context IS NULL";
        if (request.SessionId != null) { sql += " AND session_id=?"; values.Add(request.SessionId); }
        if (request.ModuleId != null) { sql += " AND json_extract(payload,'$.HandlerId')=?"; values.Add(request.ModuleId); }
        return (sql, values);
    }

    /// <summary>Aggregates safe metadata on the SQLite worker without exporting original event rows.</summary>
    /// <param name="request">Validated filters, grouping dimension and event budget.</param>
    /// <param name="cancellation">Cancels abandoned scans between bounded pages and individual records.</param>
    internal Task<GainReport> GainAsync(JsonElement request, CancellationToken cancellation = default) => GainAsync(GainSelection.Parse(request), cancellation);

    /// <summary>Aggregates a closed selection without encoding transport filters.</summary>
    /// <param name="request">Detached filter values.</param>
    /// <param name="cancellation">Cancels abandoned scans.</param>
    internal Task<GainReport> GainAsync(GainSelection request, CancellationToken cancellation = default) => ExecuteAsync(() =>
    {
        int maximum = request.MaxEvents;
        if (maximum < 1 || maximum > 1000000) throw new InvalidDataException("InvalidGainEventBudget");
        var accumulator = new GainAccumulator(request.GroupBy);
        if (!File.Exists(path)) return accumulator.Build(true);
        using var database = new Database(path, false);
        var (selection, filters) = Select(request);
        bool tokenTable = database.Query("SELECT name FROM sqlite_master WHERE type='table' AND name='quiet2_delivery_tokens'", []).Count != 0;
        long? timestamp = null; string? identifier = null; int consumed = 0;
        // Stryker disable once Statement : the read transaction keeps every page of one scan in one snapshot against other writers, which no single-threaded case can interleave
        database.Execute("BEGIN", []);
        try
        {
            // Cancellation is checked before each record, so an abandoned scan stops between pages and between records alike.
            while (true)
            {
                string sql = selection; var values = new List<object>(filters);
                if (timestamp.HasValue)
                {
                    sql += " AND (timestamp_ms>? OR (timestamp_ms=? AND id>?))";
                    values.Add(timestamp.Value); values.Add(timestamp.Value); values.Add(identifier!);
                }
                // Stryker disable once Linq,Arithmetic : any page holding the rest of the budget and one record more gives the same report; the size bounds memory only
                int count = Math.Min(128, maximum - consumed + 1);
                sql += " ORDER BY timestamp_ms,id LIMIT ?"; values.Add(count);
                var rows = database.Query(sql, values.ToArray());
                foreach (var row in rows)
                {
                    cancellation.ThrowIfCancellationRequested();
                    if (consumed == maximum) return accumulator.Build(false);
                    string payload = (string)row["payload"];
                    if (System.Text.Encoding.UTF8.GetByteCount(payload) > Protocol.HeaderLimit - 4096) throw new InvalidDataException("MeasurementRowTooLarge");
                    var safe = MeasurementProjection.Read(payload);
                    var record = safe.Deserialize<MeasurementRecord>() ?? throw new InvalidDataException("InvalidMeasurementRecord");
                    TokenMeasurement[]? tokens = record.DeliveryId != null && tokenTable
                        ? database.Query("SELECT token_profile,token_version,output_tokens FROM quiet2_delivery_tokens WHERE delivery_id=?", [record.DeliveryId])
                            .Select(item => new TokenMeasurement((string)item["token_profile"], (string)item["token_version"], (long)item["output_tokens"])).ToArray() : null;
                    accumulator.Add(record, tokens);
                    consumed++; timestamp = (long)row["timestamp_ms"]; identifier = (string)row["id"];
                }
                if (rows.Count < count) return accumulator.Build(true);
            }
        }
        // Stryker disable once Statement,Block : the connection is disposed just after, which ends the read transaction too
        finally { database.TryRollback(); }
    });
}
