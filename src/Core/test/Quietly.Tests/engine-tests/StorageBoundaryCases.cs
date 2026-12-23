using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Quietly;
using Quietly.Storage;

/// <summary>SQLite loading, connection lifetime, listing pages and the write gate, over real files.</summary>
internal static class StorageBoundaryCases
{
    /// <summary>Registers the cases; each one owns its database files.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quietly-storage-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            await run("the SQLite resolver answers only its alias, loads the library when none is kept, and lists every Linux candidate", () =>
            {
                Require(Sqlite.Resolve("another", typeof(Sqlite).Assembly, null) == IntPtr.Zero, "Another library name was resolved");
                IntPtr kept = Sqlite.loaded;
                try
                {
                    Sqlite.loaded = IntPtr.Zero;
                    IntPtr first = Sqlite.Resolve("quietly_sqlite", typeof(Sqlite).Assembly, null);
                    Require(first != IntPtr.Zero && Sqlite.Resolve("quietly_sqlite", typeof(Sqlite).Assembly, null) == first, "The alias was not loaded once and kept");
                }
                finally { Sqlite.loaded = kept; }
                Require(Sqlite.SystemCandidates(false, false, Architecture.X64).SequenceEqual(["/usr/lib/x86_64-linux-gnu/libsqlite3.so.0", "/lib/x86_64-linux-gnu/libsqlite3.so.0", "/usr/lib/libsqlite3.so.0", "/lib/libsqlite3.so.0", "/usr/lib64/libsqlite3.so.0"]),
                    "Linux candidates changed");
                return Task.CompletedTask;
            });

            await run("a database creates its directory only when it may write, indexes its schema and reports SQLite errors by code", () =>
            {
                string absent = Path.Combine(directory, "absent");
                try { using var reader = new Database(Path.Combine(absent, "deeper", "read.sqlite"), false); throw new InvalidOperationException("A missing file was opened"); }
                catch (InvalidOperationException error) when (error.Message == "SQLite 14: unable to open database file") { }
                Require(!Directory.Exists(absent), "A read-only open created a directory");
                using var created = new Database(Path.Combine(absent, "deeper", "write.sqlite"), true);
                string indexes = string.Join(",", created.Query("SELECT name FROM sqlite_master WHERE type='index' AND name LIKE 'quiet2%' ORDER BY name", []).Select(row => (string)row["name"]));
                Require(indexes == "quiet2_context,quiet2_time", "Schema indexes: " + indexes);
                var row = created.Query("SELECT NULL AS missing, 'x' AS text, 2 AS number, 2.5 AS real", [])[0];
                Require(row["missing"] is null && (string)row["text"] == "x" && (long)row["number"] == 2 && (double)row["real"] == 2.5, "Column types were not converted");
                return Task.CompletedTask;
            });

            if (!OperatingSystem.IsWindows())
            {
                await run("a writable database narrows an existing shared file to its owner and keeps an owner-only file as it is", () =>
                {
                    // Registered outside Windows only; the guard states it for the platform analyzer.
                    if (OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("UnixOnlyCase");
                    const UnixFileMode ownerOnly = UnixFileMode.UserRead | UnixFileMode.UserWrite;
                    string file = Path.Combine(directory, "shared.sqlite");
                    File.WriteAllBytes(file, []);
                    File.SetUnixFileMode(file, ownerOnly | UnixFileMode.GroupRead | UnixFileMode.OtherRead);
                    using (new Database(file, true)) { }
                    Require(File.GetUnixFileMode(file) == ownerOnly, "A shared database file kept its group or other access: " + File.GetUnixFileMode(file));
                    using (new Database(file, true)) { }
                    Require(File.GetUnixFileMode(file) == ownerOnly, "An owner-only database file changed mode: " + File.GetUnixFileMode(file));
                    return Task.CompletedTask;
                });
            }

            await run("a closed database leaves no handle on its file, whether its statements were cached, one-shot or refused", () =>
            {
                string file = Path.Combine(directory, "handles.sqlite");
                using (var cached = new Database(file, true, cacheStatements: true))
                {
                    cached.PrepareStatement("SELECT count(*) AS n FROM quiet2_events");
                    cached.Query("SELECT count(*) AS n FROM quiet2_events", []);
                }
                // Windows refuses to delete a file that a leaked statement or an unclosed connection still holds.
                File.Delete(file);
                using (var single = new Database(file, true))
                {
                    single.Query("SELECT 1 AS one", []);
                    try { single.Execute("SELECT ?", []); throw new InvalidOperationException("A missing binding was accepted"); }
                    catch (ArgumentException error) when (error.Message == "SqliteBindingCountMismatch") { }
                }
                File.Delete(file);
                Require(!File.Exists(file), "The database file stayed");
                return Task.CompletedTask;
            });

            await run("a listing pages by time then identity, by count and by bytes, and resumes after its cursor", async () =>
            {
                string file = Path.Combine(directory, "pages.sqlite");
                await using (var empty = new MeasurementStore(file))
                {
                    var none = Json(await empty.QueryAsync(Selection(null)));
                    Require(none.GetProperty("Rows").GetArrayLength() == 0 && none.GetProperty("Complete").GetBoolean() && !File.Exists(file), "A missing database was not an empty complete listing");
                }
                using (var database = new Database(file, true))
                    for (int index = 128; index >= 0; index--)
                        database.Execute("INSERT INTO quiet2_events(id,kind,timestamp_ms,payload) VALUES(?,?,?,?)", ["e" + index.ToString("D3"), "invocation", 1000L + index / 2, "{\"InvocationId\":\"e" + index.ToString("D3") + "\"}"]);
                await using var store = new MeasurementStore(file);
                var first = Json(await store.QueryAsync(Selection(null)));
                string[] ids = first.GetProperty("Rows").EnumerateArray().Select(row => row.GetProperty("InvocationId").GetString()!).ToArray();
                Require(ids.Length == 128 && ids[0] == "e000" && ids[1] == "e001" && ids[127] == "e127" && !first.GetProperty("Complete").GetBoolean(), "The first page: " + ids.Length + " " + ids.FirstOrDefault());
                var after = first.GetProperty("After");
                Require(after.GetProperty("Timestamp").GetInt64() == 1063 && after.GetProperty("Id").GetString() == "e127", "The cursor: " + after.GetRawText());
                var rest = Json(await store.QueryAsync(Selection(after)));
                Require(rest.GetProperty("Rows").GetArrayLength() == 1 && rest.GetProperty("Complete").GetBoolean() && rest.GetProperty("After").ValueKind == JsonValueKind.Null, "The last page: " + rest.GetRawText());

                // Two rows fill the page exactly, counting two separator bytes each; the smallest third row no longer fits.
                string sized = Path.Combine(directory, "bytes.sqlite");
                int room = Protocol.HeaderLimit / 2 - 1024 - 4;
                using (var database = new Database(sized, true))
                {
                    database.Execute("INSERT INTO quiet2_events(id,kind,timestamp_ms,payload) VALUES(?,?,?,?)", ["b1", "invocation", 1L, Payload("b1", room / 2)]);
                    database.Execute("INSERT INTO quiet2_events(id,kind,timestamp_ms,payload) VALUES(?,?,?,?)", ["b2", "invocation", 2L, Payload("b2", room - room / 2)]);
                    database.Execute("INSERT INTO quiet2_events(id,kind,timestamp_ms,payload) VALUES(?,?,?,?)", ["b3", "invocation", 3L, "{}"]);
                }
                await using var bytes = new MeasurementStore(sized);
                var page = Json(await bytes.QueryAsync(Selection(null)));
                Require(page.GetProperty("Rows").GetArrayLength() == 2 && page.GetProperty("After").GetProperty("Id").GetString() == "b2", "The byte budget: " + page.GetProperty("Rows").GetArrayLength());
            });

            await run("reads neither create nor write a foreign or older file and never wait for writers, while saves and scrubs do", async () =>
            {
                string foreign = Path.Combine(directory, "foreign.sqlite");
                using (var database = new Database(foreign, true)) database.Execute("PRAGMA user_version=0", []);
                await using (var store = new MeasurementStore(foreign))
                {
                    await Fails("Not a Quietly database.", () => store.QueryAsync(Selection(null)));
                    await Fails("Not a Quietly database.", () => store.GainAsync(new GainSelection(0, long.MaxValue)));
                }

                string file = Path.Combine(directory, "gate.sqlite");
                await using var gated = new MeasurementStore(file);
                var timings = await gated.MeasureSaveAsync(new MeasurementRecord("g1"), "invocation");
                Require(timings is { WriterPreparationMs: > 0, WriteGateWaitMs: >= 0 and < 60000, WriterAlreadyPrepared: false }, "First save timings: " + timings);
                await gated.SaveAsync(new MeasurementRecord("g2"), "invocation");
                Task<int> scrub;
                using (await MeasurementWriteGate.EnterAsync(file))
                {
                    await gated.QueryAsync(Selection(null)).WaitAsync(TimeSpan.FromSeconds(20));
                    await gated.GainAsync(new GainSelection(0, long.MaxValue)).WaitAsync(TimeSpan.FromSeconds(20));
                    scrub = gated.ScrubAsync(true);
                    await Task.Delay(200);
                    Require(!scrub.IsCompleted, "A scrub did not wait for the write gate");
                }
                Require(await scrub.WaitAsync(TimeSpan.FromSeconds(20)) == 0, "The scrub changed safe rows");

                // A canceled scan stops before its next record, even one that would end the budget.
                using var canceled = new CancellationTokenSource();
                canceled.Cancel();
                bool stopped = false;
                try { await gated.GainAsync(new GainSelection(0, long.MaxValue, MaxEvents: 1), canceled.Token); }
                catch (OperationCanceledException) { stopped = true; }
                Require(stopped, "A canceled scan completed");
            });
        }
        finally { try { Directory.Delete(directory, true); } catch (IOException) { } }
    }

    /// <summary>A stored payload of exactly the given UTF-8 length.</summary>
    private static string Payload(string id, int length)
    {
        string prefix = "{\"InvocationId\":\"" + id + "\",\"Context\":\"";
        string text = prefix + new string('x', length - prefix.Length - 2) + "\"}";
        Require(Encoding.UTF8.GetByteCount(text) == length, "The payload fixture missed its size");
        return text;
    }

    /// <summary>Control filters of a listing over all time, optionally after a cursor.</summary>
    private static JsonElement Selection(JsonElement? after) => after is { } cursor
        ? JsonSerializer.SerializeToElement(new { From = 0L, To = long.MaxValue, After = cursor })
        : JsonSerializer.SerializeToElement(new GainSelection(0, long.MaxValue));

    /// <summary>Serializes a store reply.</summary>
    private static JsonElement Json(object value) => JsonSerializer.SerializeToElement(value);

    /// <summary>Requires an operation to fail with exactly one message.</summary>
    private static async Task Fails(string message, Func<Task> action)
    {
        try { await action(); }
        catch (InvalidOperationException error) when (error.Message == message) { return; }
        throw new InvalidOperationException("Expected " + message);
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
