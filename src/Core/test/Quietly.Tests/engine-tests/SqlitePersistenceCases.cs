using System.Collections;
using System.Reflection;
using System.Text.Json;
using Quietly;
using Quietly.Storage;

/// <summary>Independent persistence, resource ownership and prepared-binding invariants over real SQLite.</summary>
internal static class SqlitePersistenceCases
{
    /// <summary>Runs deterministic lifecycle regressions, seeded value properties and malformed-binding cases.</summary>
    /// <param name="run">Owning companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quietly-sqlite-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            await run("SQLite lazy store and rejected metadata create no database", async () =>
            {
                string file = Path.Combine(directory, "lazy.sqlite");
                await using var store = new MeasurementStore(file);
                var result = JsonSerializer.SerializeToElement(await store.QueryAsync(Query()));
                Require(result.GetProperty("Rows").GetArrayLength() == 0 && !File.Exists(file), "An empty read created storage");
                try { await store.SaveAsync(JsonSerializer.SerializeToElement(new { InvocationId = "unsafe", Data = "private" }), "invocation"); throw new Exception("Unsafe metadata accepted"); }
                catch (InvalidDataException) { }
                Require(!File.Exists(file), "Rejected metadata created storage");
                var first = await store.MeasureSaveAsync(new MeasurementRecord("timed-first"), "invocation");
                var second = await store.MeasureSaveAsync(new MeasurementRecord("timed-second"), "invocation");
                Require(first is { WriterAlreadyPrepared: false } && second is { WriterAlreadyPrepared: true }, "Save timers lost writer preparation/reuse identity");
                foreach (var timing in new[] { first!, second! })
                    foreach (double value in new[] { timing.QueueWaitMs, timing.WriteGateWaitMs, timing.ValidationMs, timing.WriterPreparationMs, timing.SqliteWriteMs })
                        Require(double.IsFinite(value) && value >= 0, "Save timer invented an invalid duration");
                using var reader = new Database(file, false);
                var rows = reader.Query("SELECT payload FROM quiet2_events", []);
                Require(rows.Count == 2 && rows.All(row => !((string)row["payload"]).Contains("QueueWaitMs", StringComparison.Ordinal)), "Diagnostic save changed persistence cardinality or leaked timers into storage");
            });
            await run("SQLite preparation is nonblocking serialized once and drained before disposal", async () =>
            {
                string file = Path.Combine(directory, "prepared.sqlite");
                using var release = new ManualResetEventSlim();
                var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                int opens = 0;
                Database? connection = null;
                var connections = new List<Database>();
                var store = new MeasurementStore(file, value => {
                    Interlocked.Increment(ref opens); entered.SetResult();
                    if (!release.Wait(TimeSpan.FromSeconds(15))) throw new TimeoutException("Fixture preparation gate was not released");
                    connection = new Database(value, true, cacheStatements: true);
                    connections.Add(connection);
                    return connection;
                });
                try
                {
                    store.BeginPreparation();
                    await entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
                    // As many requests as the queue has places: queued again, they would leave none for the saves below.
                    for (int i = 0; i < 64; i++) store.BeginPreparation();
                    // Each save is one commit to the disk: few of them, so a slow disk stays within the limits below.
                    var saves = Enumerable.Range(0, 8).Select(i => store.SaveAsync(new MeasurementRecord("prepared-" + i, Context: "prepared"), "invocation")).ToArray();
                    var measured = store.MeasureSaveAsync(new MeasurementRecord("prepared-measured"), "invocation");
                    Require(saves.All(task => !task.IsCompleted), "Save bypassed pending initialization");
                    var disposal = store.DisposeAsync().AsTask();
                    Require(!disposal.IsCompleted, "Disposal abandoned accepted writes");
                    release.Set();
                    await Task.WhenAll(saves).WaitAsync(TimeSpan.FromSeconds(15));
                    var measuredResult = await measured.WaitAsync(TimeSpan.FromSeconds(15));
                    Require(measuredResult is { WriterAlreadyPrepared: true, QueueWaitMs: > 0 }, "Measured save bypassed worker preparation or queue");
                    await disposal.WaitAsync(TimeSpan.FromSeconds(15));
                    Require(opens == 1, "Preparation or later writes opened another connection");
                    using var independent = new Database(file, false);
                    Require((long)independent.Query("SELECT COUNT(*) AS n FROM quiet2_events", [])[0]["n"] == 9, "Accepted writes were lost");
                    try { connection!.Execute("SELECT 1", []); throw new Exception("Writer survived disposal"); }
                    catch (ObjectDisposedException) { }
                }
                finally { release.Set(); await store.DisposeAsync(); foreach (var owned in connections) owned.Dispose(); }
            });
            await run("SQLite preparation failure is observed by saves without reopening or killing reads", async () =>
            {
                string file = Path.Combine(directory, "failure.sqlite");
                int opens = 0;
                await using var store = new MeasurementStore(file, _ => { Interlocked.Increment(ref opens); throw new IOException("ExpectedStorageFailure"); });
                store.BeginPreparation();
                for (int i = 0; i < 3; i++)
                {
                    try { await store.SaveAsync(new MeasurementRecord("failure-" + i), "invocation"); throw new Exception("Storage failure was hidden"); }
                    catch (IOException error) when (error.Message == "ExpectedStorageFailure") { }
                    store.BeginPreparation();
                }
                Require(opens == 1 && !File.Exists(file), "Failed initialization retried or created storage");
                _ = await store.QueryAsync(Query());
            });
            await run("SQLite cached statements reuse handles and release generated Unicode and null bindings", () =>
            {
                using var database = new Database(Path.Combine(directory, "bindings.sqlite"), true, cacheStatements: true);
                const string sql = "SELECT ? AS text, ? AS number";
                IntPtr statement = database.PrepareCached(sql);
                var random = new Random(186203);
                for (int i = 0; i < 256; i++)
                {
                    string? text = i % 3 == 0 ? null : "é漢🙂'" + random.NextInt64();
                    long number = random.NextInt64();
                    var row = database.Query(sql, [text!, number])[0];
                    Require((text is null ? row["text"] is null : (string)row["text"] == text) && (long)row["number"] == number, "Rebinding changed a typed value");
                    Require(database.PrepareCached(sql) == statement, "The compiled statement was replaced");
                    Require(Sqlite.sqlite3_step(statement) == 100 && Sqlite.sqlite3_column_type(statement, 0) == 5 && Sqlite.sqlite3_column_type(statement, 1) == 5, "A completed statement retained bound values");
                    Require(Sqlite.sqlite3_reset(statement) == 0, "Independent binding observation could not reset");
                }
                return Task.CompletedTask;
            });
            await run("SQLite failed bindings and constraints leave reusable statements and transactions clean", () =>
            {
                using var database = new Database(Path.Combine(directory, "recovery.sqlite"), true, cacheStatements: true);
                database.Execute("CREATE TABLE sample(id INTEGER PRIMARY KEY,value TEXT)", []);
                const string insert = "INSERT INTO sample(id,value) VALUES(?,?)";
                database.Execute(insert, [1L, "initial"]);
                try { database.Execute(insert, [1L, "must-not-replace"]); throw new Exception("Duplicate primary key accepted"); }
                catch (InvalidOperationException error) when (error.Message.StartsWith("SQLite ", StringComparison.Ordinal)) { }
                foreach (object[] malformed in new object[][] { [], [2L], [2L, "extra", 3L], [2L, new object()] })
                {
                    bool rejected = false;
                    try { database.Execute(insert, malformed); }
                    catch (Exception error) when (error is ArgumentException or InvalidCastException) { rejected = true; }
                    Require(rejected, "Malformed parameter vector was accepted");
                }
                database.Execute(insert, [2L, null!]);
                var rows = database.Query("SELECT id,value FROM sample ORDER BY id", []);
                Require(rows.Count == 2 && (string)rows[0]["value"] == "initial" && rows[1]["value"] is null, "Failed reuse changed committed rows");
                return Task.CompletedTask;
            });
            await run("SQLite binds and reads every value kind, refuses empty statements and keeps a failed step or rollback contained", () =>
            {
                using var database = new Database(Path.Combine(directory, "kinds.sqlite"), true);
                database.Execute("CREATE TABLE kinds(d REAL,f REAL,m REAL,w TEXT)", []);
                database.Execute("INSERT INTO kinds(d,f,m,w) VALUES(?,?,?,?)", [1.5d, 2.5f, 3.5m, System.Management.Automation.PSObject.AsPSObject("wrapped")]);
                var row = database.Query("SELECT d,f,m,w,1 AS i,NULL AS n FROM kinds", []).Single();
                Require(Equals(row["d"], 1.5d) && Equals(row["f"], 2.5d) && Equals(row["m"], 3.5d) && Equals(row["w"], "wrapped") && Equals(row["i"], 1L) && row["n"] is null,
                    "A value kind changed: " + string.Join(",", row.Select(pair => pair.Key + "=" + pair.Value)));
                foreach (string empty in new[] { "", "  -- comment only" })
                {
                    string refused = "";
                    try { database.Execute(empty, []); } catch (InvalidOperationException error) { refused = error.Message; }
                    Require(refused == "EmptySqlStatement", "An empty statement was accepted: " + refused);
                }
                string overflow = "";
                try { database.Query("SELECT abs(-9223372036854775807 - 1) AS v", []); } catch (InvalidOperationException error) { overflow = error.Message; }
                Require(overflow.StartsWith("SQLite 1: integer overflow", StringComparison.Ordinal), "A failed step was not reported: " + overflow);
                database.TryRollback();
                Require(database.Query("SELECT COUNT(*) AS n FROM kinds", [])[0]["n"] is 1L, "A rollback without a transaction changed the rows");
                return Task.CompletedTask;
            });

            await run("SQLite refuses a newer, foreign or uninitialized database and joins a schema another writer finished first", async () =>
            {
                string Refusal(string path, bool create)
                {
                    try { using var opened = new Database(path, create); return ""; }
                    catch (InvalidOperationException error) { return error.Message; }
                }
                string newer = Path.Combine(directory, "newer.sqlite");
                using (var database = new Database(newer, true)) database.Execute("PRAGMA user_version=2", []);
                Require(Refusal(newer, true) == "Unsupported Quietly schema.", "A newer schema was accepted");
                string foreign = Path.Combine(directory, "foreign.sqlite");
                using (var database = new Database(foreign, true)) database.Execute("PRAGMA user_version=0", []);
                Require(Refusal(foreign, true) == "Foreign database.", "A foreign database was adopted");
                // Windows deletes neither file while a refused connection still holds it.
                File.Delete(newer);
                File.Delete(foreign);
                string empty = Path.Combine(directory, "empty.sqlite");
                File.WriteAllBytes(empty, []);
                Require(Refusal(empty, false) == "Not a Quietly database.", "An uninitialized database was read");

                string raced = Path.Combine(directory, "raced.sqlite");
                using (var holder = new Database(raced, true))
                {
                    holder.Execute("DROP TABLE quiet2_events", []);
                    holder.Execute("PRAGMA user_version=0", []);
                    holder.Execute("BEGIN IMMEDIATE", []);
                    // The contender reads version 0, then waits on the write lock while the holder completes the schema.
                    Task<Database> contender = Task.Run(() => new Database(raced, true));
                    await Task.Delay(500);
                    holder.Execute("CREATE TABLE quiet2_events(id TEXT PRIMARY KEY)", []);
                    holder.Execute("PRAGMA user_version=1", []);
                    holder.Execute("COMMIT", []);
                    using Database joined = await contender.WaitAsync(TimeSpan.FromSeconds(30));
                    Require(joined.Query("PRAGMA user_version", [])[0]["user_version"] is 1L, "The contender did not join the finished schema");
                }
            });

            await run("SQLite loads the bundled library, falls back to a system candidate and refuses an invalid or missing one", () =>
            {
                Require(Sqlite.BundledName(true, false) == "e_sqlite3.dll" && Sqlite.BundledName(false, true) == "libe_sqlite3.dylib" && Sqlite.BundledName(false, false) == "libe_sqlite3.so", "Bundled names changed");
                Require(Sqlite.SystemCandidates(true, false, System.Runtime.InteropServices.Architecture.X64).Single().EndsWith("winsqlite3.dll", StringComparison.Ordinal), "Windows candidate changed");
                Require(Sqlite.SystemCandidates(false, true, System.Runtime.InteropServices.Architecture.Arm64).SequenceEqual(["/usr/lib/libsqlite3.dylib"]), "macOS candidate changed");
                Require(Sqlite.SystemCandidates(false, false, System.Runtime.InteropServices.Architecture.Arm64)[0] == "/usr/lib/aarch64-linux-gnu/libsqlite3.so.0"
                    && Sqlite.SystemCandidates(false, false, System.Runtime.InteropServices.Architecture.X64)[1] == "/lib/x86_64-linux-gnu/libsqlite3.so.0"
                    && Sqlite.SystemCandidates(false, false, System.Runtime.InteropServices.Architecture.X64).Length == 5, "Linux candidates changed");
                string name = Sqlite.BundledName(OperatingSystem.IsWindows(), OperatingSystem.IsMacOS());
                string bundled = Path.GetFullPath(Database.NativeDirectory);
                Require(Sqlite.Load(bundled, name, []) != IntPtr.Zero, "The bundled library did not load");
                Require(Sqlite.Load("relative", name, ["missing-sqlite-library", Path.Combine(bundled, name)]) != IntPtr.Zero, "A later candidate was not tried");
                Require(Sqlite.Load(directory, name, [Path.Combine(bundled, name)]) != IntPtr.Zero, "A directory without the bundled file did not fall back");
                string invalid = Path.Combine(directory, "invalid");
                Directory.CreateDirectory(invalid);
                File.WriteAllText(Path.Combine(invalid, name), "not a library");
                string bad = "", missing = "";
                try { Sqlite.Load(invalid, name, []); } catch (BadImageFormatException error) { bad = error.Message; }
                try { Sqlite.Load("relative", name, ["missing-sqlite-library"]); } catch (DllNotFoundException error) { missing = error.Message; }
                Require(bad == "BundledSQLiteInvalid" && missing.StartsWith("Quietly requires the system SQLite library", StringComparison.Ordinal), "Refusals: " + bad + " | " + missing);
                return Task.CompletedTask;
            });

            await run("SQLite statement cache is bounded and connection disposal releases every handle", () =>
            {
                var database = new Database(Path.Combine(directory, "bounded.sqlite"), true, cacheStatements: true);
                try
                {
                    for (int i = 0; i < 64; i++) Require((long)database.Query("SELECT " + i + " AS value", [])[0]["value"] == i, "Uncached SQL changed result");
                    var cache = (IDictionary)typeof(Database).GetField("statements", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(database)!;
                    Require(cache.Count is > 0 and <= 16, "Statement cache grew beyond its bound");
                    database.Dispose(); database.Dispose();
                    Require(cache.Count == 0, "Disposal retained prepared statement handles");
                    try { database.Query("SELECT 1", []); throw new Exception("Disposed connection accepted a query"); }
                    catch (ObjectDisposedException) { }
                }
                finally { database.Dispose(); }
                return Task.CompletedTask;
            });
            await run("SQLite write coordination normalizes paths, isolates databases and releases idle registrations", async () =>
            {
                int before = GateUsers();
                var random = new Random(186204);
                for (int i = 0; i < 24; i++)
                {
                    string file = Path.Combine(directory, "gate-" + random.NextInt64() + ".sqlite");
                    string alias = Path.Combine(directory, ".", Path.GetFileName(file));
                    if (OperatingSystem.IsWindows()) alias = alias.ToUpperInvariant();
                    var owner = await MeasurementWriteGate.EnterAsync(file);
                    var waiting = MeasurementWriteGate.EnterAsync(alias).AsTask();
                    try
                    {
                        Require(!waiting.IsCompleted, "Equivalent paths admitted concurrent writes");
                        using var independent = await MeasurementWriteGate.EnterAsync(file + ".other").AsTask().WaitAsync(TimeSpan.FromSeconds(5));
                        Require(!File.Exists(file), "Coordination created a database");
                    }
                    finally { owner.Dispose(); owner.Dispose(); using var successor = await waiting.WaitAsync(TimeSpan.FromSeconds(2)); }
                }
                foreach (string? malformed in new[] { null, "", "\0", "bad\0.sqlite" })
                {
                    bool rejected = false;
                    try { using var unexpected = await MeasurementWriteGate.EnterAsync(malformed!); }
                    catch (ArgumentException) { rejected = true; }
                    Require(rejected, "Malformed database path was accepted");
                }
                Require(GateUsers() == before, "Idle database registrations were retained");
            });
            await run("SQLite stores await shared writer ownership before opening a contending connection", async () =>
            {
                string file = Path.Combine(directory, "coordinated.sqlite");
                using var release = new ManualResetEventSlim();
                var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                var secondOpened = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                await using var first = new MeasurementStore(file, value => {
                    var database = new Database(value, true, cacheStatements: true);
                    try
                    {
                        database.Execute("BEGIN IMMEDIATE", []);
                        entered.SetResult();
                        if (!release.Wait(TimeSpan.FromSeconds(15))) throw new TimeoutException("Fixture writer was not released");
                        database.Execute("ROLLBACK", []);
                        return database;
                    }
                    catch { database.Dispose(); throw; }
                });
                await using var second = new MeasurementStore(Path.Combine(directory, ".", "coordinated.sqlite"), value => {
                    secondOpened.SetResult();
                    return new Database(value, true, cacheStatements: true);
                });
                Task? secondSave = null;
                try
                {
                    first.BeginPreparation();
                    await entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
                    secondSave = second.SaveAsync(new MeasurementRecord("coordinated-second"), "invocation");
                    using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                    while (GateUsers(file) < 2 && !secondOpened.Task.IsCompleted) await Task.Delay(1, deadline.Token);
                    Require(!secondOpened.Task.IsCompleted && !secondSave.IsCompleted, "A contending store opened SQLite before obtaining ownership");
                }
                finally { release.Set(); if (secondSave is not null) await secondSave.WaitAsync(TimeSpan.FromSeconds(10)); }
                await first.SaveAsync(new MeasurementRecord("coordinated-first"), "invocation");
                using var independent = new Database(file, false);
                Require((long)independent.Query("SELECT COUNT(*) AS n FROM quiet2_events", [])[0]["n"] == 2, "Coordinated writers lost committed rows");
            });
            await run("SQLite independent persistent writers preserve committed rows without holding idle locks", async () =>
            {
                var random = new Random(186205);
                foreach (int count in new[] { 2, 3, 4 })
                {
                    string file = Path.Combine(directory, "writers-" + count + ".sqlite");
                    var stores = Enumerable.Range(0, count).Select(_ => new MeasurementStore(file)).ToArray();
                    var expected = Enumerable.Range(0, 64).Select(i => "writer-" + i).ToArray();
                    try
                    {
                        foreach (var store in stores) store.BeginPreparation();
                        await Task.WhenAll(expected.Select(id => stores[random.Next(count)].SaveAsync(new MeasurementRecord(id), "invocation")));
                        using var independent = new Database(file, false);
                        var actual = independent.Query("SELECT id FROM quiet2_events ORDER BY id", []).Select(row => (string)row["id"]);
                        Require(actual.SequenceEqual(expected.Order(StringComparer.Ordinal)), "Independent writers lost or duplicated committed rows");
                        independent.Execute("BEGIN", []); independent.Execute("COMMIT", []);
                    }
                    finally { foreach (var store in stores) await store.DisposeAsync(); }
                }
            });
            await run("SQLite preparation flag has identical direct and wire defaults and rejects malformed types", () =>
            {
                foreach (bool? enabled in new bool?[] { null, false, true })
                {
                    var header = Start();
                    if (enabled.HasValue) header["PrepareMeasurements"] = enabled.Value;
                    var direct = new LocalMetadataRequest(header, _ => throw new Exception("Unexpected adapter"));
                    var wire = InvocationRequest.Parse(JsonSerializer.SerializeToElement(header));
                    Require(direct.Start!.PrepareMeasurements == (enabled ?? false) && wire.PrepareMeasurements == (enabled ?? false), "Preparation defaults or host mapping diverged");
                }
                var malformed = new List<object?> { null, "true", 1, new object[] { true }, new Hashtable() };
                var random = new Random(284901);
                for (int i = 0; i < 128; i++) malformed.Add((i % 3) switch { 0 => (object)random.NextInt64(), 1 => "flag-" + random.NextInt64(), _ => new object[] { random.NextDouble() } });
                foreach (object? value in malformed)
                {
                    var header = Start(); header["PrepareMeasurements"] = value;
                    bool directRejected = false, wireRejected = false;
                    try { _ = new LocalMetadataRequest(header, _ => throw new Exception()); } catch (Exception error) when (error is InvalidDataException or InvalidCastException) { directRejected = true; }
                    try { _ = InvocationRequest.Parse(JsonSerializer.SerializeToElement(header)); } catch (InvalidOperationException) { wireRejected = true; }
                    Require(directRejected && wireRejected, "Malformed preparation flag crossed a host boundary");
                }
                return Task.CompletedTask;
            });
        }
        finally
        {
            // A disposal mutant may deliberately leak a native file handle. Keep its fixture as
            // evidence instead of replacing the already recorded assertion failure with a crash.
            try { Directory.Delete(directory, recursive: true); }
            catch (IOException) { Console.Error.WriteLine("SQLite fixture retained: " + directory); }
        }
    }

    /// <summary>Builds valid native metadata without creating a process.</summary>
    private static Hashtable Start() => new() {
        ["Action"] = "start", ["InvocationId"] = "sqlite-start", ["FilePath"] = "not-launched", ["ArgumentList"] = Array.Empty<string>(),
        ["WorkingDirectory"] = Path.GetTempPath(), ["Environment"] = new Hashtable(), ["Transport"] = "Pipe", ["Columns"] = 120, ["Rows"] = 40,
        ["TimeoutSeconds"] = 5.0, ["SuccessExitCodes"] = new[] { 0 }, ["KeepInputOpen"] = false,
    };

    /// <summary>Reads the complete owned fixture interval.</summary>
    private static JsonElement Query() => JsonSerializer.SerializeToElement(new { From = 0L, To = long.MaxValue });

    /// <summary>Observes ownership only to synchronize the regression without timing-based absence assertions.</summary>
    /// <param name="path">Optional full-path registration; null counts all retained users.</param>
    private static int GateUsers(string? path = null)
    {
        var type = typeof(MeasurementWriteGate);
        var sync = type.GetField("sync", BindingFlags.Static | BindingFlags.NonPublic)!.GetValue(null)!;
        lock (sync)
        {
            var entries = (IDictionary)type.GetField("entries", BindingFlags.Static | BindingFlags.NonPublic)!.GetValue(null)!;
            if (path is null) return entries.Count;
            var entry = entries[Path.GetFullPath(path)];
            return entry is null ? 0 : (int)entry.GetType().GetField("Users", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(entry)!;
        }
    }

    /// <summary>Checks an independently known persistence or lifecycle invariant.</summary>
    /// <param name="condition">Required condition.</param>
    /// <param name="message">Diagnostic on failure.</param>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
