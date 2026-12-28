namespace Quietly;

/// <summary>Coordinates active measurement writes to the same full path within this process.</summary>
internal static class MeasurementWriteGate
{
    /// <summary>Protects registration and removal of owners and asynchronous waiters.</summary>
    private static readonly object sync = new();
    /// <summary>Retains entries only while an operation owns or awaits them.</summary>
    private static readonly Dictionary<string, Entry> entries = new(PathKeys.Comparer);

    /// <summary>Waits without blocking a worker thread; different database paths remain independent.</summary>
    /// <param name="path">Database path, normalized without creating or opening a file.</param>
    /// <returns>An idempotent lease released after the complete SQLite operation.</returns>
    internal static async ValueTask<IDisposable> EnterAsync(string path)
    {
        string key = Path.GetFullPath(path);
        Entry entry;
        lock (sync)
        {
            if (!entries.TryGetValue(key, out entry!)) entries.Add(key, entry = new Entry());
            entry.Users++;
        }
        await entry.Semaphore.WaitAsync();
        return new Lease(key, entry);
    }

    /// <summary>One live database's owner and pending operations.</summary>
    private sealed class Entry
    {
        /// <summary>Serializes operations rather than relying on SQLite's busy timeout for local arbitration. It never
        /// creates its wait handle, so it holds nothing to dispose.</summary>
        internal readonly SemaphoreSlim Semaphore = new(1, 1);
        /// <summary>Owners plus waiters, changed only while holding sync.</summary>
        internal int Users;

        /// <summary>Lets the next operation in and removes the registration once nobody uses it.</summary>
        /// <param name="key">Normalized registration key.</param>
        internal void Release(string key)
        {
            lock (sync)
            {
                Semaphore.Release();
                if (--Users == 0) entries.Remove(key);
            }
        }
    }

    /// <summary>Releases ownership and removes the last unused registration.</summary>
    /// <param name="key">Normalized registration key.</param>
    /// <param name="entry">Entry owned by this operation.</param>
    private sealed class Lease(string key, Entry entry) : IDisposable
    {
        /// <summary>Null after the first disposal, including concurrent disposal attempts.</summary>
        private Entry? owned = entry;

        /// <summary>Releases exactly once without retaining an idle database registration.</summary>
        /// <remarks>Only the first disposal takes the entry: no guard is left whose inversion would keep the gate shut.</remarks>
        public void Dispose() => Interlocked.Exchange(ref owned, null)?.Release(key);
    }
}
