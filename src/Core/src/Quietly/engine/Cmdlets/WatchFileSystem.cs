namespace Quietly.Cmdlets;

/// <summary>One change that the file system reported under a watched path.</summary>
/// <param name="Kind">Created, Updated, Deleted, Renamed or Metadata.</param>
/// <param name="Path">Full path of the file or directory, after the change.</param>
/// <param name="OldPath">Full path before a rename; null for the other kinds.</param>
/// <param name="Time">When the notification arrived, in UTC.</param>
public sealed record WatchChange(string Kind, string Path, string? OldPath, DateTimeOffset Time);

/// <summary>Why one cycle of a repeated call runs, and what changed on disk since the previous one.</summary>
/// <param name="Trigger">Start, Timer, KeyPress or FileSystem.</param>
/// <param name="Changes">Changes collected since the previous cycle, in arrival order; empty without -Watch.</param>
/// <param name="Overflow">True when changes are missing: more arrived than a batch keeps, or the system lost notifications.</param>
public sealed record WatchBatch(string Trigger, IReadOnlyList<WatchChange> Changes, bool Overflow);

/// <summary>Gathers the changes of watcher threads into bounded batches, ready once the paths have been quiet.</summary>
/// <param name="settle">Quiet period that ends a batch.</param>
/// <param name="time">Clock; tests supply their own.</param>
internal sealed class WatchChangeCollector(TimeSpan settle, TimeProvider time)
{
    /// <summary>Most changes one batch keeps; later ones are dropped and reported as an overflow.</summary>
    internal const int Limit = 1000;

    /// <summary>A batch is ready at the latest this many quiet periods after its first change, however steady the writes.</summary>
    internal const int LongestWait = 20;

    private readonly object gate = new();
    private readonly List<WatchChange> pending = [];
    private bool waiting, overflow;
    private long first, last;
    private string? failure;

    /// <summary>The first failure a watcher reported, or null. The watching loop raises it; a watcher thread cannot.</summary>
    internal string? Failure { get { lock (gate) return failure; } }

    /// <summary>True when changes wait and the quiet period, or the longest wait, has passed.</summary>
    internal bool Ready
    {
        get
        {
            lock (gate)
            {
                if (!waiting) return false;
                long now = time.GetTimestamp();
                return time.GetElapsedTime(last, now) >= settle || time.GetElapsedTime(first, now) >= settle * LongestWait;
            }
        }
    }

    /// <summary>Records one change. A repeat of the change before it is dropped; both restart the quiet period.</summary>
    /// <param name="kind">Created, Updated, Deleted, Renamed or Metadata.</param>
    /// <param name="path">Full path after the change.</param>
    /// <param name="oldPath">Full path before a rename; null otherwise.</param>
    internal void Add(string kind, string path, string? oldPath)
    {
        lock (gate)
        {
            Stamp();
            if (pending.Count > 0 && pending[^1].Kind == kind && pending[^1].Path == path && pending[^1].OldPath == oldPath) return;
            if (pending.Count == Limit) overflow = true;
            else pending.Add(new WatchChange(kind, path, oldPath, time.GetUtcNow()));
        }
    }

    /// <summary>Records that the system lost notifications: the next batch is incomplete.</summary>
    internal void ReportLoss() { lock (gate) { Stamp(); overflow = true; } }

    /// <summary>Records a watcher failure; only the first one is kept.</summary>
    /// <param name="message">Watched folder and the reason the system gave.</param>
    internal void Fail(string message) { lock (gate) failure ??= message; }

    /// <summary>Records an error that a system watcher raised: lost notifications are a loss, anything else is a failure.</summary>
    /// <param name="folder">Watched folder, which the failure names.</param>
    /// <param name="error">What the watcher raised.</param>
    internal void ReportError(string folder, Exception error)
    {
        if (error is InternalBufferOverflowException) ReportLoss();
        else Fail(folder + ": " + error.Message);
    }

    /// <summary>Hands over everything collected so far, ready or not, and starts an empty batch.</summary>
    /// <param name="trigger">What starts the cycle that receives the batch.</param>
    internal WatchBatch Take(string trigger)
    {
        lock (gate)
        {
            var batch = new WatchBatch(trigger, pending.ToArray(), overflow);
            pending.Clear();
            waiting = overflow = false;
            return batch;
        }
    }

    private void Stamp()
    {
        last = time.GetTimestamp();
        if (!waiting) first = last;
        waiting = true;
    }
}

/// <summary>Owns the system watchers of one repeated call and feeds the changes it keeps to a collector.</summary>
internal sealed class WatchSource : IDisposable
{
    private readonly List<FileSystemWatcher> watchers = [];
    private readonly WatchPathFilter filter;
    private readonly WatchChangeCollector collector;
    private readonly StringComparer names;

    private WatchSource(WatchPathFilter filter, WatchChangeCollector collector, StringComparer names) =>
        (this.filter, this.collector, this.names) = (filter, collector, names);

    /// <summary>Starts watching. A directory is watched with its subdirectories, a file alone.</summary>
    /// <param name="roots">Full paths of the files and directories to watch.</param>
    /// <param name="skip">Inline patterns of paths to drop.</param>
    /// <param name="skipFiles">Full paths of files of such patterns.</param>
    /// <param name="only">Inline patterns a path must match.</param>
    /// <param name="onlyFiles">Full paths of files of such patterns.</param>
    /// <param name="windows">True to compare names without case, as a Windows file system does.</param>
    /// <param name="collector">Receives the kept changes, the losses and the failures.</param>
    /// <exception cref="InvalidOperationException">WatchPathNotFound, WatchUnavailable, or the code of a pattern or of a pattern file.</exception>
    internal static WatchSource Start(IReadOnlyList<string> roots, string[] skip, string[] skipFiles, string[] only, string[] onlyFiles, bool windows, WatchChangeCollector collector)
    {
        var targets = new List<(string Folder, string? File)>();
        foreach (string root in roots)
        {
            if (Directory.Exists(root)) targets.Add((root, null));
            // An existing file has a folder: its full path is never a root.
            else if (File.Exists(root)) targets.Add((Path.GetDirectoryName(root)!, root));
            else throw new InvalidOperationException("WatchPathNotFound: " + root);
        }
        var source = new WatchSource(WatchPathFilter.Create(targets.Select(target => target.Folder).ToArray(), skip, skipFiles, only, onlyFiles, windows), collector, PathKeys.For(windows));
        try
        {
            foreach ((string folder, string? file) in targets)
            {
                source.Add(folder, file, metadata: false);
                source.Add(folder, file, metadata: true);
            }
        }
        catch
        {
            // Stryker disable once Statement : the watchers started before the failure feed a collector that nobody reads; stopping them only frees them sooner
            source.Dispose();
            throw;
        }
        return source;
    }

    /// <summary>Stops every watcher. A notification already under way may still reach the collector.</summary>
    public void Dispose()
    {
        foreach (FileSystemWatcher watcher in watchers) watcher.Dispose();
    }

    /// <summary>Starts one system watcher. Content and metadata need one each: a change does not say which it is.</summary>
    /// <param name="folder">Watched directory.</param>
    /// <param name="file">The one file to report, or null for the whole tree.</param>
    /// <param name="metadata">True to report attribute, security and creation-time changes; false for names, writes and sizes.</param>
    private void Add(string folder, string? file, bool metadata)
    {
        try
        {
            NotifyFilters filters = metadata ? NotifyFilters.Attributes | NotifyFilters.Security | NotifyFilters.CreationTime
                : NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size;
            // inotify has no security notification: asked for one, .NET reports the content writes, which are no metadata. Attributes cover the owner and the mode.
            // Stryker disable once all : Unix only; the mutation campaign runs on Windows, and the Linux coverage run executes this line.
            if (!OperatingSystem.IsWindows()) filters &= ~NotifyFilters.Security;
            var watcher = new FileSystemWatcher(folder)
            {
                IncludeSubdirectories = file is null,
                InternalBufferSize = 65536,
                NotifyFilter = filters,
            };
            watchers.Add(watcher);
            // Uncaught on a watcher thread, an exception would end the PowerShell process: the watching loop raises it instead.
            void Handle(string kind, string path, string? oldPath)
            {
                try { Report(kind, path, oldPath, file); }
                catch (Exception error) { collector.ReportError(folder, error); }
            }
            if (metadata) watcher.Changed += (_, change) => Handle("Metadata", change.FullPath, null);
            else
            {
                watcher.Created += (_, change) => Handle("Created", change.FullPath, null);
                watcher.Changed += (_, change) => Handle("Updated", change.FullPath, null);
                watcher.Deleted += (_, change) => Handle("Deleted", change.FullPath, null);
                watcher.Renamed += (_, change) => Handle("Renamed", change.FullPath, change.OldFullPath);
            }
            watcher.Error += (_, error) => collector.ReportError(folder, error.GetException());
            watcher.EnableRaisingEvents = true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or PlatformNotSupportedException)
        {
            // The code is the innermost message, which callers read: the system error is quoted, not chained.
            throw new InvalidOperationException("WatchUnavailable: " + folder + ": " + error.Message);
        }
    }

    /// <summary>Keeps or drops one notification. Runs on a watcher thread.</summary>
    private void Report(string kind, string path, string? oldPath, string? file)
    {
        if (file is not null && !names.Equals(path, file) && !names.Equals(oldPath, file)) return;
        bool directory = Directory.Exists(path);
        // Windows reports a write on a directory when one of its entries changes; that entry reports its own change.
        if (kind == "Updated" && directory) return;
        // A path that is gone no longer says what it was. It is matched as a directory, so a skipped directory stays silent when it is removed.
        bool folder = directory || !File.Exists(path);
        if (filter.IsWatched(path, folder) || (oldPath is not null && filter.IsWatched(oldPath, folder))) collector.Add(kind, path, oldPath);
    }
}
