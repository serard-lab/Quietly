using System.Text;
using System.Text.Json;
using Quietly;
using Quietly.Storage;

/// <summary>Store bounds, identity conflicts, selections and failed writers over real SQLite files.</summary>
internal static class MeasurementStoreCases
{
    /// <summary>Registers the cases; each one owns its database file.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quietly-store-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            await run("measured saves of transport JSON and of a delivery report timings and store their columns", async () =>
            {
                string file = Path.Combine(directory, "measured.sqlite");
                await using (var store = new MeasurementStore(file))
                {
                    var json = await store.MeasureSaveAsync(JsonSerializer.SerializeToElement(new { InvocationId = "json-1", Context = "c", Role = "Probe" }), "invocation");
                    var delivery = await store.MeasureSaveAsync(new MeasurementRecord("inv", DeliveryId: "d-1", OutputBytes: 3, Format: "json"), "delivery");
                    Require(json is { WriterAlreadyPrepared: false } && delivery is { WriterAlreadyPrepared: true }, "The timers lost the writer state");
                    Require(double.IsFinite(delivery!.SqliteWriteMs) && delivery.SqliteWriteMs >= 0, "The delivery timer has no write duration");
                }
                using var reader = new Database(file, false);
                var rows = reader.Query("SELECT id,kind,context,role FROM quiet2_events ORDER BY id", []);
                Require(rows.Count == 2, "Measured saves did not store one row each");
                Require((string)rows[0]["id"] == "d-1" && (string)rows[0]["kind"] == "delivery" && rows[0]["context"] is null && rows[0]["role"] is null, "The delivery columns are wrong");
                Require((string)rows[1]["id"] == "json-1" && (string)rows[1]["kind"] == "invocation" && (string)rows[1]["context"] == "c" && (string)rows[1]["role"] == "Probe", "The invocation columns are wrong");
            });

            await run("a delivery identity reused with another kind, invocation, size or format is refused and rolled back", async () =>
            {
                string file = Path.Combine(directory, "identity.sqlite");
                await using var store = new MeasurementStore(file);
                var delivery = new MeasurementRecord("inv", DeliveryId: "d", OutputBytes: 3, Format: "json");
                await store.SaveAsync(delivery, "delivery");
                await store.SaveAsync(delivery, "delivery");
                await store.SaveAsync(new MeasurementRecord("x"), "invocation");
                foreach (var (conflict, label) in new (MeasurementRecord, string)[]
                {
                    (delivery with { InvocationId = "other" }, "invocation"), (delivery with { OutputBytes = 4 }, "size"),
                    (delivery with { Format = "yaml" }, "format"), (new MeasurementRecord("x", DeliveryId: "x"), "kind"),
                })
                {
                    try { await store.SaveAsync(conflict with { TokenMeasurements = [new("o200k_base", "v1", 1)] }, "delivery"); throw new InvalidOperationException("A conflicting " + label + " was accepted"); }
                    catch (InvalidDataException error) when (error.Message == "DeliveryIdentityConflict") { }
                }
                using var reader = new Database(file, false);
                Require((long)reader.Query("SELECT COUNT(*) AS n FROM quiet2_events", [])[0]["n"]! == 2, "A conflict left a row");
                Require((long)reader.Query("SELECT COUNT(*) AS n FROM quiet2_delivery_tokens", [])[0]["n"]! == 0, "A conflict left a token measurement");
            });

            await run("a row exactly at the save limit is stored, listed and aggregated, and one byte more is refused", async () =>
            {
                string file = Path.Combine(directory, "limit.sqlite");
                int target = Protocol.HeaderLimit - 4096;
                var exact = AtSize(target);
                Require(Size(exact) == target, "The fixture missed the limit");
                await using var store = new MeasurementStore(file);
                await store.SaveAsync(exact, "invocation");
                var listed = JsonSerializer.SerializeToElement(await store.QueryAsync(Selection()));
                Require(listed.GetProperty("Rows").GetArrayLength() == 1 && listed.GetProperty("Complete").GetBoolean(), "The row at the limit was not listed");
                Require(Encoding.UTF8.GetByteCount(listed.GetProperty("Rows")[0].GetRawText()) == target, "The listed row changed size");
                var report = await store.GainAsync(new GainSelection(0, long.MaxValue));
                Require(JsonSerializer.SerializeToElement(report.Summary).GetRawText().Length > 0, "The row at the limit was not aggregated");
                try { await store.SaveAsync(exact with { InvocationId = "exacu", Command = "x" }, "invocation"); throw new InvalidOperationException("A row over the limit was saved"); }
                catch (InvalidDataException error) when (error.Message == "MeasurementRowTooLarge") { }
            });

            await run("stored rows over the limit or without a record fail their reads with a code", async () =>
            {
                string large = Path.Combine(directory, "large.sqlite"), empty = Path.Combine(directory, "null.sqlite");
                Raw(large, """{"InvocationId":"big","Context":" """ + new string('x', Protocol.HeaderLimit - 4096) + "\"}");
                Raw(empty, "null");
                await using (var store = new MeasurementStore(large))
                {
                    await Fails("MeasurementRowTooLarge", () => store.QueryAsync(Selection()));
                    await Fails("MeasurementRowTooLarge", () => store.GainAsync(new GainSelection(0, long.MaxValue)));
                }
                await using (var store = new MeasurementStore(empty))
                    await Fails("InvalidMeasurementRecord", () => store.GainAsync(new GainSelection(0, long.MaxValue)));
            });

            await run("selections keep only generic events or only one module", async () =>
            {
                string file = Path.Combine(directory, "select.sqlite");
                await using var store = new MeasurementStore(file);
                await store.SaveAsync(new MeasurementRecord("g1", HandlerId: "m1"), "invocation");
                await store.SaveAsync(new MeasurementRecord("c1", Context: "c", HandlerId: "m2"), "invocation");
                await store.SaveAsync(new MeasurementRecord("c2", Context: "c", HandlerId: "m1"), "invocation");
                Require(await Ids(store, Selection(generic: true)) == "g1", "The generic selection is wrong");
                Require(await Ids(store, Selection(module: "m1")) == "c2,g1", "The module selection is wrong");
                Require(await Ids(store, Selection()) == "c1,c2,g1", "The open selection is wrong");
            });

            await run("the gain event budget is bounded on both sides before any file is read, and a scrub of no file changes nothing", async () =>
            {
                string file = Path.Combine(directory, "absent.sqlite");
                await using var store = new MeasurementStore(file);
                foreach (int budget in new[] { 1, 1000000 }) await store.GainAsync(new GainSelection(0, long.MaxValue, MaxEvents: budget));
                foreach (int budget in new[] { 0, 1000001 })
                    await Fails("InvalidGainEventBudget", () => store.GainAsync(new GainSelection(0, long.MaxValue, MaxEvents: budget)));
                Require(await store.ScrubAsync(true) == 0 && !File.Exists(file), "A scrub of no file changed something");
            });

            await run("a writer that fails after it opened is closed and its error is kept for the next save", async () =>
            {
                string file = Path.Combine(directory, "readonly.sqlite");
                new Database(file, true).Dispose();
                var opened = new List<Database>(); int opens = 0;
                await using (var store = new MeasurementStore(file, value => { opens++; var database = new Database(value, false); opened.Add(database); return database; }))
                {
                    for (int attempt = 0; attempt < 2; attempt++)
                    {
                        try { await store.SaveAsync(new MeasurementRecord("ro-" + attempt), "invocation"); throw new InvalidOperationException("A read-only writer saved"); }
                        catch (InvalidOperationException error) when (error.Message.StartsWith("SQLite ", StringComparison.Ordinal)) { }
                    }
                }
                Require(opens == 1, "The failed writer was opened again");
                // A closed connection refuses its next statement instead of running it.
                try { opened[0].Execute("SELECT 1", []); throw new InvalidOperationException("The failed writer stayed open"); }
                catch (ObjectDisposedException) { }
            });

            await run("a writer checks every statement against the stored tables before its first write", async () =>
            {
                string file = Path.Combine(directory, "mismatched.sqlite");
                using (var foreign = new Database(file, true)) foreign.Execute("CREATE TABLE quiet2_delivery_tokens(other TEXT)", []);
                await using (var store = new MeasurementStore(file))
                {
                    // An invocation touches no token, yet a token table that later deliveries cannot use refuses it.
                    try { await store.SaveAsync(new MeasurementRecord("mismatched"), "invocation"); throw new InvalidOperationException("A save used mismatched tables"); }
                    catch (InvalidOperationException error) when (error.Message.StartsWith("SQLite ", StringComparison.Ordinal)) { }
                }
                using var stored = new Database(file, false);
                Require((long)stored.Query("SELECT COUNT(*) AS n FROM quiet2_events", [])[0]["n"] == 0, "A refused writer stored a measurement");
            });
        }
        finally { try { Directory.Delete(directory, true); } catch (IOException) { } }
    }

    /// <summary>Builds an invocation whose stored JSON has exactly the requested UTF-8 size.</summary>
    /// <param name="target">Byte count.</param>
    private static MeasurementRecord AtSize(int target)
    {
        static MeasurementRecord With(int sources, string context, string module) => new("exact", Context: context, HandlerId: module, Command: "",
            Sources: Enumerable.Range(0, sources).Select(index => new SourceMeasurement(index.ToString("D128"), "Business")).ToArray());
        // The first source adds no separator, every later one adds a comma.
        int first = Size(With(1, "", "")), step = Size(With(2, "", "")) - first;
        int count = (target - first) / step + 1;
        Require(count <= 4096, "The fixture needs more sources than a record holds");
        int rest = target - Size(With(count, "", ""));
        Require(rest is >= 0 and <= 510, "The fixture cannot pad the record");
        return With(count, new string('c', Math.Min(rest, 255)), new string('m', rest - Math.Min(rest, 255)));
    }

    /// <summary>UTF-8 size of the JSON a save stores.</summary>
    /// <param name="record">Invocation record.</param>
    private static int Size(MeasurementRecord record) => Encoding.UTF8.GetByteCount(MeasurementModels.Validate(record, "invocation").GetRawText());

    /// <summary>Writes one stored row directly, as an older or damaged writer could have.</summary>
    /// <param name="file">New database file.</param>
    /// <param name="payload">Stored JSON text.</param>
    private static void Raw(string file, string payload)
    {
        using var database = new Database(file, true);
        database.Execute("INSERT INTO quiet2_events(id,kind,timestamp_ms,payload) VALUES(?,?,?,?)", ["raw", "invocation", 1L, payload]);
    }

    /// <summary>Control filters of a listing over all time.</summary>
    private static JsonElement Selection(bool generic = false, string? module = null) =>
        JsonSerializer.SerializeToElement(new GainSelection(0, long.MaxValue, Generic: generic, ModuleId: module));

    /// <summary>Lists the identifiers a selection returns, sorted.</summary>
    private static async Task<string> Ids(MeasurementStore store, JsonElement selection)
    {
        var listed = JsonSerializer.SerializeToElement(await store.QueryAsync(selection));
        return string.Join(",", listed.GetProperty("Rows").EnumerateArray().Select(row => row.GetProperty("InvocationId").GetString()).Order(StringComparer.Ordinal));
    }

    /// <summary>Requires an operation to fail with exactly one stable code.</summary>
    private static async Task Fails(string code, Func<Task> action)
    {
        try { await action(); }
        catch (InvalidDataException error) when (error.Message == code) { return; }
        throw new InvalidOperationException("Expected " + code);
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
