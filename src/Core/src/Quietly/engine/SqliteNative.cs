#nullable disable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;

namespace Quietly.Storage {
    // SQLite's stable C API. No CLI, NuGet download, or dependency on another module.
    // https://www.sqlite.org/c3ref/open.html
    // https://www.sqlite.org/c3ref/bind_blob.html
    /// <summary>Native sqlite contract used by the isolated runtime.</summary>
    internal static class Sqlite {
        /// <summary>Native library contract used by the isolated runtime.</summary>
        const string Library = "quietly_sqlite";
        /// <summary>Installs the resolver for the native SQLite library.</summary>
        /// <remarks>One-time static assembly initialization; loads the binary only on the first native import.</remarks>
        static Sqlite() { NativeLibrary.SetDllImportResolver(typeof(Sqlite).Assembly, Resolve); }
        /// <summary>Guards the one library every SQLite import of the process binds to.</summary>
        static readonly object LoadGate = new();
        /// <summary>The first SQLite library loaded; later imports reuse it.</summary>
        /// <remarks>.NET calls the resolver once per imported function. A handle opened by one SQLite library must never reach another, so a later change of Database.NativeDirectory cannot switch libraries.</remarks>
        internal static IntPtr loaded;
        /// <summary>Resolves the SQLite alias to a bundled or system binary.</summary>
        /// <remarks>The first call tries Database.NativeDirectory, then platform system names, and keeps the library it loads for every later import. Returns zero for another alias and throws DllNotFoundException if SQLite cannot be loaded.</remarks>
        /// <param name="name">Library alias requested by the .NET runtime.</param>
        /// <param name="assembly">Requesting assembly supplied by .NET; unused by this resolver.</param>
        /// <param name="path">Search policy supplied by .NET; unused by this resolver.</param>
        /// <returns>Native library handle, or IntPtr.Zero for another name.</returns>
        internal static IntPtr Resolve(string name, Assembly assembly, DllImportSearchPath? path) {
            if (name != Library) return IntPtr.Zero;
            lock (LoadGate) {
                if (loaded == IntPtr.Zero) loaded = Load();
                return loaded;
            }
        }
        /// <summary>Loads the bundled SQLite library of this platform when Database.NativeDirectory holds one, otherwise the system library.</summary>
        /// <returns>Native library handle.</returns>
        static IntPtr Load() => Load(Database.NativeDirectory, BundledName(OperatingSystem.IsWindows(), OperatingSystem.IsMacOS()),
            SystemCandidates(OperatingSystem.IsWindows(), OperatingSystem.IsMacOS(), RuntimeInformation.ProcessArchitecture));
        /// <summary>File name of the bundled SQLite library of a platform.</summary>
        /// <param name="windows">True on Windows.</param>
        /// <param name="macOS">True on macOS.</param>
        internal static string BundledName(bool windows, bool macOS) => windows ? "e_sqlite3.dll" : macOS ? "libe_sqlite3.dylib" : "libe_sqlite3.so";
        /// <summary>System SQLite libraries of a platform, in the order they are tried.</summary>
        /// <param name="windows">True on Windows.</param>
        /// <param name="macOS">True on macOS.</param>
        /// <param name="architecture">Process architecture; selects the Linux multiarch directory.</param>
        internal static string[] SystemCandidates(bool windows, bool macOS, Architecture architecture) {
            if (windows) return [Path.Combine(Environment.SystemDirectory, "winsqlite3.dll")];
            if (macOS) return ["/usr/lib/libsqlite3.dylib"];
            string multiarch = (architecture == Architecture.Arm64 ? "aarch64" : "x86_64") + "-linux-gnu";
            return ["/usr/lib/" + multiarch + "/libsqlite3.so.0", "/lib/" + multiarch + "/libsqlite3.so.0", "/usr/lib/libsqlite3.so.0", "/lib/libsqlite3.so.0", "/usr/lib64/libsqlite3.so.0"];
        }
        /// <summary>Loads a bundled library from a fully qualified directory, otherwise the first system candidate that loads.</summary>
        /// <param name="nativeDirectory">Directory of the bundled library; a relative one is ignored.</param>
        /// <param name="bundledName">File name of the bundled library.</param>
        /// <param name="candidates">System libraries tried in order.</param>
        /// <returns>Native library handle.</returns>
        /// <exception cref="BadImageFormatException">BundledSQLiteInvalid when the bundled file exists but does not load.</exception>
        /// <exception cref="DllNotFoundException">When no candidate loads.</exception>
        internal static IntPtr Load(string nativeDirectory, string bundledName, string[] candidates) {
            string bundled = Path.Combine(nativeDirectory, bundledName);
            if (Path.IsPathFullyQualified(bundled) && File.Exists(bundled)) {
                if (NativeLibrary.TryLoad(bundled, out IntPtr bundledHandle)) return bundledHandle;
                throw new BadImageFormatException("BundledSQLiteInvalid");
            }
            foreach (string candidate in candidates)
                if (NativeLibrary.TryLoad(candidate, out IntPtr handle)) return handle;
            throw new DllNotFoundException("Quietly requires the system SQLite library (winsqlite3 or libsqlite3).");
        }
        /// <summary>Opens a SQLite handle with the supplied flags.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="path">UTF-8 path to the SQLite file.</param>
        /// <param name="db">Connection handle returned as output.</param>
        /// <param name="flags">Native open flags.</param>
        /// <param name="vfs">Pointer to the VFS name; zero uses the default VFS.</param>
        /// <returns>SQLite code to check.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string path, out IntPtr db, int flags, IntPtr vfs);
        /// <summary>Requests closure of a SQLite handle.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="db">Native connection handle to close.</param>
        /// <returns>SQLite close code.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_close_v2(IntPtr db);
        /// <summary>Reads the error message associated with a connection.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="db">Native handle associated with the error.</param>
        /// <returns>Native pointer to UTF-8 text read immediately by Database.Check.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr sqlite3_errmsg(IntPtr db);
        /// <summary>Configures the busy timeout for a database.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="db">Native connection handle.</param>
        /// <param name="ms">Requested maximum timeout in milliseconds.</param>
        /// <returns>SQLite code to check.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_busy_timeout(IntPtr db, int ms);
        /// <summary>Compiles SQL text into a native statement.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="db">Native connection.</param>
        /// <param name="sql">Query encoded as UTF-8 by marshalling.</param>
        /// <param name="length">Native text length; -1 uses its NUL terminator.</param>
        /// <param name="statement">Statement handle returned as output.</param>
        /// <param name="tail">Output address for the remaining text; IntPtr.Zero ignores it here.</param>
        /// <returns>SQLite code to check.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int sqlite3_prepare_v2(IntPtr db, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql, int length, out IntPtr statement, IntPtr tail);
        /// <summary>Releases a prepared SQLite statement.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Statement handle to release.</param>
        /// <returns>SQLite finalization code.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_finalize(IntPtr statement);
        /// <summary>Resets execution without clearing the bound values.</summary>
        /// <param name="statement">Owned prepared statement.</param>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_reset(IntPtr statement);
        /// <summary>Releases all values retained by a prepared statement.</summary>
        /// <param name="statement">Owned prepared statement.</param>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_clear_bindings(IntPtr statement);
        /// <summary>Returns the number of positional bindings required by a statement.</summary>
        /// <param name="statement">Owned prepared statement.</param>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_bind_parameter_count(IntPtr statement);
        /// <summary>Advances a SQLite statement.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Prepared and bound statement to advance.</param>
        /// <returns>Native code; 100 indicates a row and 101 indicates completion in this adapter.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_step(IntPtr statement);
        /// <summary>Binds a SQL NULL value to a parameter.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Prepared statement.</param>
        /// <param name="index">One-based parameter index.</param>
        /// <returns>SQLite code to check.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_bind_null(IntPtr statement, int index);
        /// <summary>Binds a signed 64-bit integer to a parameter.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Prepared statement.</param>
        /// <param name="index">One-based parameter index.</param>
        /// <param name="value">Integer value to bind.</param>
        /// <returns>SQLite code to check.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_bind_int64(IntPtr statement, int index, long value);
        /// <summary>Binds a double-precision floating-point value to a parameter.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Prepared statement.</param>
        /// <param name="index">One-based parameter index.</param>
        /// <param name="value">Floating-point value to bind.</param>
        /// <returns>SQLite code to check.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_bind_double(IntPtr statement, int index, double value);
        /// <summary>Binds UTF-8 text to a SQL parameter.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Prepared statement.</param>
        /// <param name="index">One-based parameter index.</param>
        /// <param name="value">UTF-8 buffer containing the text and its terminator.</param>
        /// <param name="length">Text byte count, excluding the terminator.</param>
        /// <param name="destructor">Native ownership policy; the adapter uses -1 to request a copy.</param>
        /// <returns>SQLite code to check.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_bind_text(IntPtr statement, int index, byte[] value, int length, IntPtr destructor);
        /// <summary>Reads the number of columns in a statement.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Prepared statement.</param>
        /// <returns>Number of result columns.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_column_count(IntPtr statement);
        /// <summary>Reads the native name of a column.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Prepared statement.</param>
        /// <param name="column">Zero-based column index.</param>
        /// <returns>UTF-8 pointer immediately converted to a .NET string.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr sqlite3_column_name(IntPtr statement, int column);
        /// <summary>Reads the SQLite type code of the current value.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Statement positioned on a row.</param>
        /// <param name="column">Zero-based column index.</param>
        /// <returns>Type code used to select the .NET conversion.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern int sqlite3_column_type(IntPtr statement, int column);
        /// <summary>Reads a column as a signed 64-bit integer.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Statement positioned on a row.</param>
        /// <param name="column">Zero-based column index.</param>
        /// <returns>Native integer value.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern long sqlite3_column_int64(IntPtr statement, int column);
        /// <summary>Reads a column as a double-precision floating-point value.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Statement positioned on a row.</param>
        /// <param name="column">Zero-based column index.</param>
        /// <returns>Native floating-point value.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern double sqlite3_column_double(IntPtr statement, int column);
        /// <summary>Reads a column as UTF-8 text.</summary>
        /// <remarks>Internal P/Invoke declaration for the SQLite C API; handles are owned by Database and no sqlite3 executable is launched.</remarks>
        /// <param name="statement">Statement positioned on a row.</param>
        /// <param name="column">Zero-based column index.</param>
        /// <returns>Native pointer immediately converted to a .NET string.</returns>
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr sqlite3_column_text(IntPtr statement, int column);
    }

    /// <summary>Native database contract used by the isolated runtime.</summary>
    public sealed class Database : IDisposable {
        /// <summary>Native native directory contract used by the isolated runtime.</summary>
        // Stryker disable once String : any relative directory is ignored, as this empty one is
        public static string NativeDirectory = "";
        /// <summary>Native db contract used by the isolated runtime.</summary>
        IntPtr db;
        /// <summary>Opt-in, bounded statement ownership for a serialized writer.</summary>
        private readonly Dictionary<string, IntPtr> statements = new(StringComparer.Ordinal);
        /// <summary>Zero retains the one-shot behavior used by independent readers.</summary>
        private readonly int statementCapacity;
        /// <summary>Opens a Quietly database and initializes its schema when permitted.</summary>
        /// <remarks>Uses FULLMUTEX and a 2000 ms busy timeout. When creating, rejects a foreign database, then transactionally initializes Quietly schema 1. Read-only mode requires Quietly schema 1. Closes the handle on error.</remarks>
        /// <param name="path">Path to the SQLite file to open.</param>
        /// <param name="create">True permits reading, writing, creation and migration; false enforces read-only access.</param>
        // Stryker disable once Boolean : reusing statements changes no result, only how often they are compiled
        public Database(string path, bool create) : this(path, create, false) { }

        /// <summary>Opens a connection with optional bounded statement reuse for a serialized owner.</summary>
        /// <param name="path">Path to the SQLite file to open.</param>
        /// <param name="create">Whether writing and schema initialization are permitted.</param>
        /// <param name="cacheStatements">Keeps at most sixteen prepared statements until connection disposal; requires serialized access.</param>
        public Database(string path, bool create, bool cacheStatements) {
            // Stryker disable once Conditional : reusing statements changes no result, only how often they are compiled
            statementCapacity = cacheStatements ? 16 : 0;
            try {
                if (create) Protect(path);
                Check(Sqlite.sqlite3_open_v2(path, out db, (create ? 6 : 1) | 0x10000, IntPtr.Zero));
                Check(Sqlite.sqlite3_busy_timeout(db, 2000));
                long version = (long)Query("PRAGMA user_version", Array.Empty<object>())[0]["user_version"];
                if (version > 1) throw new InvalidOperationException("Unsupported Quietly schema.");
                if (create && version == 0) {
                    // A failure below leaves the transaction open; closing the connection in the catch rolls it back.
                    Execute("BEGIN IMMEDIATE", Array.Empty<object>());
                    long lockedVersion = (long)Query("PRAGMA user_version", Array.Empty<object>())[0]["user_version"];
                    // Stryker disable once all : reached only when another connection initializes the schema between the two reads, which no single-threaded case can interleave
                    if (lockedVersion == 1) { Execute("COMMIT", Array.Empty<object>()); return; }
                    long existing = (long)Query("SELECT COUNT(*) AS n FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'", Array.Empty<object>())[0]["n"];
                    if (existing != 0) throw new InvalidOperationException("Foreign database.");
                    Execute("CREATE TABLE quiet2_events(id TEXT PRIMARY KEY,kind TEXT NOT NULL,timestamp_ms INTEGER NOT NULL,parent_id TEXT,root_id TEXT,session_id TEXT,context TEXT,role TEXT,command TEXT,outcome TEXT,payload TEXT NOT NULL)", Array.Empty<object>());
                    Execute("CREATE INDEX quiet2_time ON quiet2_events(timestamp_ms)", Array.Empty<object>());
                    Execute("CREATE INDEX quiet2_context ON quiet2_events(context,session_id)", Array.Empty<object>());
                    Execute("PRAGMA user_version=1", Array.Empty<object>());
                    Execute("COMMIT", Array.Empty<object>());
                } else if (!create && version != 1) throw new InvalidOperationException("Not a Quietly database.");
            } catch { Dispose(); throw; }
        }
        /// <summary>Prepares the database file so that only its owner can read it.</summary>
        /// <remarks>History holds execution counter metadata only. SQLite gives its -wal and -shm companions the mode of the main file. An existing shared parent directory is left unchanged; Windows inherits the ACL of the profile.</remarks>
        /// <param name="path">Path to the SQLite file to open.</param>
        static void Protect(string path) {
            string directory = Path.GetDirectoryName(Path.GetFullPath(path));
            if (OperatingSystem.IsWindows()) { Directory.CreateDirectory(directory); return; }
            const UnixFileMode ownerOnly = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            // Stryker ignores a comment that leads a constant, so this one leads the first statement.
            // Stryker disable all : Unix only; the Windows mutation run cannot reach it, and the Linux tests cover it.
            Directory.CreateDirectory(directory, ownerOnly | UnixFileMode.UserExecute);
            if (File.Exists(path)) {
                if ((File.GetUnixFileMode(path) & ~ownerOnly) != 0) File.SetUnixFileMode(path, ownerOnly);
                return;
            }
            try { using var created = new FileStream(path, new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write, UnixCreateMode = ownerOnly }); }
            catch (IOException) when (File.Exists(path)) { }
            // Stryker restore all
        }
        /// <summary>Converts a SQLite error code to a .NET exception.</summary>
        /// <remarks>Accepts code zero. Other codes throw InvalidOperationException with the message of the handle.</remarks>
        /// <param name="code">SQLite result code to check.</param>
        void Check(int code) {
            // sqlite3_errmsg accepts the NULL handle of an open that could not allocate one, and then reports "out of memory".
            if (code != 0) throw new InvalidOperationException("SQLite " + code + ": " + Marshal.PtrToStringUTF8(Sqlite.sqlite3_errmsg(db)));
        }
        /// <summary>Compiles one statement or obtains its connection-owned cached handle.</summary>
        /// <param name="sql">Constant SQL text, never an interpolated business value.</param>
        internal IntPtr PrepareCached(string sql) {
            ObjectDisposedException.ThrowIf(db == IntPtr.Zero, this);
            if (statements.TryGetValue(sql, out var cached)) return cached;
            // A failed prepare leaves the statement NULL, so there is nothing to finalize on either refusal.
            Check(Sqlite.sqlite3_prepare_v2(db, sql, -1, out IntPtr statement, IntPtr.Zero));
            if (statement == IntPtr.Zero) throw new InvalidOperationException("EmptySqlStatement");
            if (statements.Count < statementCapacity) statements.Add(sql, statement);
            return statement;
        }
        /// <summary>Primes a reusable statement, finalizing it if the bounded cache cannot retain it.</summary>
        /// <param name="sql">Constant SQL text to compile before the first write.</param>
        internal void PrepareStatement(string sql) => Release(sql, PrepareCached(sql));
        /// <summary>Resets cached handles and releases bindings, or finalizes a one-shot handle.</summary>
        /// <remarks>
        /// A cached key always maps to the handle PrepareCached returned. Reset reports only the error of a failed step, which
        /// its caller already reports, and clearing bindings cannot fail, so neither result is checked.
        /// </remarks>
        /// <param name="sql">Statement cache key.</param>
        /// <param name="statement">Owned handle.</param>
        private void Release(string sql, IntPtr statement) {
            // Stryker disable once Boolean,Unary : finalizing a cached handle that is used again crashes the host, which Stryker reports as a timeout
            if (!statements.ContainsKey(sql)) {
                Sqlite.sqlite3_finalize(statement);
                // Stryker disable once Statement : resetting a finalized handle crashes the host, which Stryker reports as a timeout
                return;
            }
            // Stryker disable once Statement : since SQLite 3.6.23.1 a step resets a finished statement itself before its next run
            Sqlite.sqlite3_reset(statement);
            // Stryker disable once Statement : every parameter is bound again before each run; clearing only drops the copies of earlier values sooner
            Sqlite.sqlite3_clear_bindings(statement);
        }
        /// <summary>Prepares a query and binds every positional value without retaining earlier values.</summary>
        /// <remarks>Unwraps PSObject; binds null, UTF-8 text, floating-point values or integers. Failed operations release their bindings before reuse.</remarks>
        /// <param name="sql">Query with positional ? parameters.</param>
        /// <param name="values">Values to bind in order, using SQLite indices starting at one.</param>
        /// <returns>Prepared statement handle.</returns>
        IntPtr Prepare(string sql, object[] values) {
            IntPtr statement = IntPtr.Zero;
            try {
                statement = PrepareCached(sql);
                if (Sqlite.sqlite3_bind_parameter_count(statement) != values.Length) throw new ArgumentException("SqliteBindingCountMismatch");
                for (int i = 0; i < values.Length; i++) {
                    object value = values[i]; int code;
                if (value is not null && value.GetType().FullName == "System.Management.Automation.PSObject") value = value.GetType().GetProperty("BaseObject").GetValue(value);
                    if (value == null) code = Sqlite.sqlite3_bind_null(statement, i + 1);
                    else if (value is string text) {
                        byte[] bytes = Encoding.UTF8.GetBytes(text + "\0");
                        // Stryker disable once Unary : SQLite calls any other destructor pointer, and address 1 crashes the host
                        code = Sqlite.sqlite3_bind_text(statement, i + 1, bytes, bytes.Length - 1, new IntPtr(-1));
                    } else if (value is double || value is float || value is decimal)
                        code = Sqlite.sqlite3_bind_double(statement, i + 1, Convert.ToDouble(value, CultureInfo.InvariantCulture));
                    else code = Sqlite.sqlite3_bind_int64(statement, i + 1, Convert.ToInt64(value, CultureInfo.InvariantCulture));
                    // Stryker disable once Statement : the count is checked above, so a bind fails only for memory or a value over a gigabyte
                    Check(code);
                }
                return statement;
            } catch { if (statement != IntPtr.Zero) Release(sql, statement); throw; }
        }
        /// <summary>Ends a failed or read-only transaction; a rollback error must not replace the original outcome.</summary>
        public void TryRollback() {
            try { Execute("ROLLBACK", Array.Empty<object>()); }
            catch (Exception) { /* The caller reports the original failure; a failed rollback leaves nothing more to undo. */ }
        }
        /// <summary>Executes a SQL statement and ignores any rows it returns.</summary>
        /// <remarks>Advances to SQLITE_DONE (101), checks other outcomes and releases or resets the statement.</remarks>
        /// <param name="sql">SQL statement to execute.</param>
        /// <param name="values">Values bound to positional parameters.</param>
        public void Execute(string sql, object[] values) {
            IntPtr statement = Prepare(sql, values);
            try { int code; do { code = Sqlite.sqlite3_step(statement); } while (code == 100); if (code != 101) Check(code); }
            finally { Release(sql, statement); }
        }
        /// <summary>Reads rows from a parameterized query.</summary>
        /// <remarks>Converts columns to Int64, Double, null or UTF-8 text. Always releases or resets the statement and propagates read errors.</remarks>
        /// <param name="sql">SQL read query.</param>
        /// <param name="values">Values bound to positional parameters.</param>
        /// <returns>List of dictionaries indexed by column name.</returns>
        public List<Dictionary<string, object>> Query(string sql, object[] values) {
            var rows = new List<Dictionary<string, object>>(); IntPtr statement = Prepare(sql, values);
            try {
                int code;
                while ((code = Sqlite.sqlite3_step(statement)) == 100) {
                    var row = new Dictionary<string, object>();
                    for (int column = 0; column < Sqlite.sqlite3_column_count(statement); column++) {
                        string name = Marshal.PtrToStringUTF8(Sqlite.sqlite3_column_name(statement, column));
                        int type = Sqlite.sqlite3_column_type(statement, column);
                        // A NULL column has no text, and its NULL pointer converts to null.
                        row[name] = type == 1 ? (object)Sqlite.sqlite3_column_int64(statement, column) :
                            type == 2 ? (object)Sqlite.sqlite3_column_double(statement, column) :
                            Marshal.PtrToStringUTF8(Sqlite.sqlite3_column_text(statement, column));
                    }
                    rows.Add(row);
                }
                if (code != 101) Check(code);
            } finally { Release(sql, statement); }
            return rows;
        }
        /// <summary>Closes the SQLite handle still held.</summary>
        /// <remarks>Uses sqlite3_close_v2, then resets the handle to zero; subsequent calls have no effect.</remarks>
        public void Dispose() {
            foreach (var statement in statements.Values) Sqlite.sqlite3_finalize(statement);
            // Stryker disable once Statement : without it a second Dispose finalizes freed handles and crashes the host, which Stryker reports as a timeout
            statements.Clear();
            if (db != IntPtr.Zero) { Sqlite.sqlite3_close_v2(db); db = IntPtr.Zero; }
        }
    }
}
