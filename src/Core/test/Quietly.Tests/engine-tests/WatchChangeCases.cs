using System.Diagnostics;
using System.Security.AccessControl;
using System.Security.Principal;
using Quietly.Cmdlets;

/// <summary>The collector of file-system changes of a Watch, driven by a clock the cases move themselves, and the source that feeds it from real files.</summary>
internal static class WatchChangeCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("collected changes become ready after the quiet period, or at the latest twenty periods after the first", () =>
        {
            var clock = new Clock();
            var changes = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), clock);
            Require(!changes.Ready && changes.Failure is null, "An empty collector was ready or failed");
            clock.Advance(1000);
            Require(!changes.Ready, "Time alone made a collector ready");
            changes.Add("Created", "a", null);
            Require(!changes.Ready, "A change was ready at once");
            clock.Advance(99);
            Require(!changes.Ready, "A change was ready before the quiet period");
            clock.Advance(1);
            Require(changes.Ready, "A change was not ready at the quiet period");
            changes.Add("Updated", "a", null);
            Require(!changes.Ready, "A new change did not restart the quiet period");
            clock.Advance(100);
            Require(changes.Ready, "The restarted quiet period did not end");

            // Steady writes: one change every 90 ms never leaves a quiet period, so the longest wait ends the batch.
            var steady = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), clock);
            for (int index = 0; index < 22; index++)
            {
                steady.Add("Updated", "f" + index, null);
                clock.Advance(90);
                Require(!steady.Ready, "A steady write was ready early, after " + (index + 1) * 90 + " ms");
            }
            steady.Add("Updated", "last", null);
            clock.Advance(19);
            Require(!steady.Ready, "The longest wait ended one millisecond early");
            clock.Advance(1);
            Require(steady.Ready && WatchChangeCollector.LongestWait == 20, "The longest wait did not end the batch at twenty quiet periods");
            // The next batch counts its longest wait from its own first change.
            Require(steady.Take("FileSystem").Changes.Count == 23 && !steady.Ready, "A taken batch stayed ready");
            steady.Add("Updated", "next", null);
            clock.Advance(99);
            Require(!steady.Ready, "A new batch kept the first change of the previous one");

            var slow = new WatchChangeCollector(TimeSpan.FromMilliseconds(500), clock);
            slow.Add("Created", "a", null);
            clock.Advance(499);
            Require(!slow.Ready, "A chosen quiet period was shortened");
            clock.Advance(1);
            Require(slow.Ready, "A chosen quiet period was lengthened");
            return Task.CompletedTask;
        });

        await run("a batch keeps its changes in order with their time, drops immediate repeats and starts empty again", () =>
        {
            var clock = new Clock();
            var changes = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), clock);
            WatchBatch none = changes.Take("Start");
            Require(none.Trigger == "Start" && none.Changes.Count == 0 && !none.Overflow, "An empty batch was not empty");
            changes.Add("Created", "a", null);
            clock.Advance(10);
            changes.Add("Updated", "a", null);
            changes.Add("Updated", "a", null);
            changes.Add("Updated", "b", null);
            changes.Add("Renamed", "c", "b");
            changes.Add("Renamed", "c", "b");
            changes.Add("Renamed", "c", "a");
            changes.Add("Renamed", "c", null);
            changes.Add("Updated", "a", null);
            WatchBatch batch = changes.Take("Timer");
            string[] expected = ["Created a ", "Updated a ", "Updated b ", "Renamed c b", "Renamed c a", "Renamed c ", "Updated a "];
            Require(batch.Trigger == "Timer" && !batch.Overflow && batch.Changes.Select(change => $"{change.Kind} {change.Path} {change.OldPath}").SequenceEqual(expected),
                "Changes: " + string.Join(" | ", batch.Changes.Select(change => $"{change.Kind} {change.Path} {change.OldPath}")));
            Require(batch.Changes[0].Time == Clock.Origin && batch.Changes[1].Time == Clock.Origin + TimeSpan.FromMilliseconds(10) && batch.Changes[0].OldPath is null, "A change lost its time");
            WatchBatch after = changes.Take("KeyPress");
            Require(after.Changes.Count == 0 && after.Trigger == "KeyPress", "A taken batch was handed over twice");

            // A repeat is dropped, yet it shows that the writes go on: it restarts the quiet period.
            changes.Add("Updated", "a", null);
            clock.Advance(90);
            changes.Add("Updated", "a", null);
            clock.Advance(20);
            Require(!changes.Ready, "A dropped repeat did not restart the quiet period");
            clock.Advance(80);
            Require(changes.Ready && changes.Take("FileSystem").Changes.Count == 1, "A repeat was kept or the batch never became ready");
            // The first change of a batch has nothing before it to repeat, whatever the previous batch ended with.
            changes.Add("Updated", "a", null);
            Require(changes.Take("FileSystem").Changes.Count == 1, "A change was dropped as a repeat of the previous batch");
            return Task.CompletedTask;
        });

        await run("a batch keeps a thousand changes, reports the ones it lost, and a collector keeps its first failure", () =>
        {
            var clock = new Clock();
            var changes = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), clock);
            for (int index = 0; index < 1000; index++) changes.Add("Created", "f" + index, null);
            WatchBatch full = changes.Take("FileSystem");
            Require(WatchChangeCollector.Limit == 1000 && full.Changes.Count == 1000 && !full.Overflow && full.Changes[999].Path == "f999", "A full batch lost a change or reported an overflow");
            for (int index = 0; index < 1001; index++) changes.Add("Created", "g" + index, null);
            WatchBatch over = changes.Take("FileSystem");
            Require(over.Changes.Count == 1000 && over.Overflow && over.Changes[0].Path == "g0" && over.Changes[999].Path == "g999", "A batch over its limit did not keep its first thousand changes and say so");
            Require(!changes.Take("FileSystem").Overflow, "An overflow outlived its batch");

            // A change dropped at the limit still restarts the quiet period.
            for (int index = 0; index < 1000; index++) changes.Add("Created", "h" + index, null);
            clock.Advance(90);
            changes.Add("Created", "dropped", null);
            clock.Advance(20);
            Require(!changes.Ready, "A change over the limit did not restart the quiet period");
            _ = changes.Take("FileSystem");

            changes.ReportLoss();
            Require(!changes.Ready, "A loss was ready at once");
            clock.Advance(100);
            Require(changes.Ready, "A loss alone never became ready");
            WatchBatch lost = changes.Take("FileSystem");
            Require(lost.Overflow && lost.Changes.Count == 0 && !changes.Ready, "A loss was not reported as an overflow without changes");
            changes.Add("Created", "a", null);
            clock.Advance(50);
            changes.ReportLoss();
            clock.Advance(60);
            Require(!changes.Ready, "A loss did not restart the quiet period");
            clock.Advance(40);
            WatchBatch mixed = changes.Take("FileSystem");
            Require(mixed.Overflow && mixed.Changes.Count == 1, "A loss beside a change was not reported");

            changes.Fail("first");
            changes.Fail("second");
            Require(changes.Failure == "first", "A later failure replaced the first: " + changes.Failure);
            return Task.CompletedTask;
        });

        // No case can fill the buffer of a system watcher on demand, so this one hands its error to the collector.
        await run("a watcher error is a loss when the system dropped notifications, and otherwise a failure that names the folder", () =>
        {
            var changes = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), new Clock());
            changes.ReportError("tree", new InternalBufferOverflowException("full"));
            Require(changes.Failure is null, "Lost notifications were reported as a failure: " + changes.Failure);
            Require(changes.Take("FileSystem") is { Overflow: true, Changes.Count: 0 }, "Lost notifications were not reported as an overflow");
            changes.ReportError("tree", new IOException("gone"));
            Require(changes.Failure == "tree: gone", "A watcher error did not name its folder and its reason: " + changes.Failure);
            Require(!changes.Take("FileSystem").Overflow, "A watcher failure was reported as an overflow");
            return Task.CompletedTask;
        });

        // Uncaught, an exception on a watcher thread ends the process, and this runner with it.
        await run("an exception while a change is handled becomes the failure of the collector and names the folder", () =>
        {
            string tree = NewTree();
            try
            {
                var collector = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), new BrokenClock());
                using (WatchSource.Start([tree], [], [], [], [], OperatingSystem.IsWindows(), collector))
                {
                    File.WriteAllText(Path.Combine(tree, "a.txt"), "one");
                    var waited = Stopwatch.StartNew();
                    while (collector.Failure is null && waited.Elapsed < TimeSpan.FromSeconds(20)) Thread.Sleep(10);
                }
                Require(collector.Failure == tree + ": no clock", "The exception of a watcher thread was not reported: " + collector.Failure);
            }
            finally { DeleteTree(tree); }
            return Task.CompletedTask;
        });

        await run("a watched directory reports each kind of change with its paths, in its subdirectories too, and nothing once stopped", () =>
        {
            string tree = NewTree();
            try
            {
                string a = Path.Combine(tree, "a.txt"), b = Path.Combine(tree, "b.txt"), sub = Path.Combine(tree, "sub"), c = Path.Combine(sub, "c.txt");
                DateTimeOffset started = DateTimeOffset.UtcNow;
                var collector = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), TimeProvider.System);
                var probe = new Probe(collector);
                using (WatchSource.Start([tree], [], [], [], [], OperatingSystem.IsWindows(), collector))
                {
                    probe.Expect(() => File.WriteAllText(a, "one"), "Created", a);
                    probe.Expect(() => File.AppendAllText(a, "two"), "Updated", a);
                    // A content write is no metadata change on any host. The reverse holds on Windows only: inotify reports an attribute change as a write too.
                    Thread.Sleep(100);
                    probe.Drain();
                    Require(probe.All.All(change => change.Kind != "Metadata"), "A content write was reported as a metadata change: " + Text(probe.All));
                    int writes = probe.All.Count(change => change.Kind == "Updated");
                    probe.Expect(() => File.SetAttributes(a, FileAttributes.ReadOnly), "Metadata", a);
                    if (OperatingSystem.IsWindows()) Require(probe.All.Count(change => change.Kind == "Updated") == writes, "Windows reported an attribute change as a write: " + Text(probe.All));
                    else probe.Expect(() => File.SetAttributes(a, FileAttributes.Normal), "Updated", a);
                    File.SetAttributes(a, FileAttributes.Normal);
                    if (OperatingSystem.IsWindows())
                    {
                        // Windows only: a change of the access rules is a metadata change.
                        var file = new FileInfo(a);
                        FileSecurity security = file.GetAccessControl();
                        security.AddAccessRule(new FileSystemAccessRule(WindowsIdentity.GetCurrent().User!, FileSystemRights.ExecuteFile, AccessControlType.Deny));
                        probe.Expect(() => { if (OperatingSystem.IsWindows()) file.SetAccessControl(security); }, "Metadata", a);
                    }
                    probe.Expect(() => File.Move(a, b), "Renamed", b, a);
                    probe.Expect(() => Directory.CreateDirectory(sub), "Created", sub);
                    probe.Expect(() => File.WriteAllText(c, "one"), "Created", c);
                    probe.Expect(() => File.AppendAllText(c, "two"), "Updated", c);
                    probe.Expect(() => new DirectoryInfo(sub).Attributes |= FileAttributes.ReadOnly, "Metadata", sub);
                    new DirectoryInfo(sub).Attributes &= ~FileAttributes.ReadOnly;
                    probe.Expect(() => File.Delete(c), "Deleted", c);
                    probe.Expect(() => File.WriteAllText(a, "end"), "Created", a);
                    // A directory reports a write when one of its entries changes, some time after that entry does.
                    Thread.Sleep(300);
                    probe.Drain();
                }
                Require(probe.All[0] is { Kind: "Created" } created && created.Path == a, "The first change was not the first one made: " + Text(probe.All));
                Require(probe.All.All(change => (change.Kind == "Renamed") == (change.OldPath is not null)), "A change that is not a rename had an old path, or a rename had none: " + Text(probe.All));
                Require(probe.All.All(change => change.Time >= started && change.Time <= DateTimeOffset.UtcNow), "A change is dated outside the case");
                Require(!probe.All.Any(change => change.Kind == "Updated" && change.Path == sub), "A directory reported the write of one of its entries: " + Text(probe.All));

                // A stopped source is silent, whatever happens under its path.
                Thread.Sleep(100);
                probe.Drain();
                int before = probe.All.Count;
                File.WriteAllText(Path.Combine(tree, "late.txt"), "late");
                Thread.Sleep(300);
                probe.Drain();
                Require(probe.All.Count == before, "A stopped source still reported: " + Text(probe.All.Skip(before)));
            }
            finally { DeleteTree(tree); }
            return Task.CompletedTask;
        });

        await run("a watched file reports its own changes and renames, not those of its neighbours", () =>
        {
            string tree = NewTree();
            try
            {
                string one = Path.Combine(tree, "one.txt"), two = Path.Combine(tree, "two.txt"), moved = Path.Combine(tree, "moved.txt"), sub = Path.Combine(tree, "sub");
                File.WriteAllText(one, "1");
                File.WriteAllText(two, "2");
                Directory.CreateDirectory(sub);
                var collector = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), TimeProvider.System);
                var probe = new Probe(collector);
                using (WatchSource.Start([one], [], [], [], [], OperatingSystem.IsWindows(), collector))
                {
                    File.AppendAllText(two, "x");
                    File.WriteAllText(Path.Combine(sub, "one.txt"), "x");
                    probe.Expect(() => File.AppendAllText(one, "x"), "Updated", one);
                    File.SetAttributes(two, FileAttributes.ReadOnly);
                    probe.Expect(() => File.SetAttributes(one, FileAttributes.ReadOnly), "Metadata", one);
                    File.SetAttributes(one, FileAttributes.Normal);
                    File.SetAttributes(two, FileAttributes.Normal);
                    probe.Expect(() => File.Move(one, moved), "Renamed", moved, one);
                    probe.Expect(() => File.Move(two, one), "Renamed", one, two);
                }
                Require(probe.All.All(change => change.Path == one || change.OldPath == one), "A neighbour of the watched file was reported: " + Text(probe.All));

                if (OperatingSystem.IsWindows())
                {
                    // Windows names a file whatever the case, and reports the name as the disk holds it.
                    var other = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), TimeProvider.System);
                    using (WatchSource.Start([Path.Combine(tree, "ONE.TXT")], [], [], [], [], true, other))
                        new Probe(other).Expect(() => File.AppendAllText(one, "y"), "Updated", one);
                }
            }
            finally { DeleteTree(tree); }
            return Task.CompletedTask;
        });

        await run("skip and only patterns, inline and from files, drop changes before they are collected", () =>
        {
            string tree = NewTree();
            try
            {
                string At(string name) => Path.Combine(tree, name.Replace('/', Path.DirectorySeparatorChar));
                string rules = NewTree(), elsewhere = Path.Combine(rules, "skip.rules");
                try
                {
                    File.WriteAllText(At("skip.rules"), "cache/\n");
                    File.WriteAllText(At("only.rules"), "/src/\n");
                    File.WriteAllText(elsewhere, "cache/\n");
                    var collector = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), TimeProvider.System);
                    var probe = new Probe(collector);
                    using (WatchSource.Start([tree], ["*.log", "build/", "name/"], [At("skip.rules")], [], [], OperatingSystem.IsWindows(), collector))
                    {
                        Directory.CreateDirectory(At("build"));
                        File.WriteAllText(At("build/x.txt"), "x");
                        Directory.CreateDirectory(At("cache"));
                        File.WriteAllText(At("cache/y.txt"), "y");
                        File.WriteAllText(At("a.log"), "a");
                        // The pattern name/ is a directory: a file of that name is not skipped.
                        probe.Expect(() => File.WriteAllText(At("name"), "n"), "Created", At("name"));
                        probe.Expect(() => File.WriteAllText(At("keep.txt"), "k"), "Created", At("keep.txt"));
                        // A rename is kept when either of its two paths is.
                        probe.Expect(() => File.Move(At("keep.txt"), At("keep.log")), "Renamed", At("keep.log"), At("keep.txt"));
                        File.Move(At("keep.log"), At("other.log"));
                        probe.Expect(() => File.Move(At("other.log"), At("back.txt")), "Renamed", At("back.txt"), At("other.log"));
                        // A removed directory no longer says it was one, and stays skipped.
                        Directory.Delete(At("build"), true);
                        probe.Expect(() => File.WriteAllText(At("end.txt"), "e"), "Created", At("end.txt"));
                    }
                    string[] kept = [At("name"), At("keep.txt"), At("keep.log"), At("back.txt"), At("end.txt")];
                    Require(probe.All.All(change => kept.Contains(change.Path)), "A skipped path was reported: " + Text(probe.All));

                    var chosen = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), TimeProvider.System);
                    var only = new Probe(chosen);
                    using (WatchSource.Start([tree], ["secret*"], [], ["*.md"], [At("only.rules")], OperatingSystem.IsWindows(), chosen))
                    {
                        File.WriteAllText(At("b.c"), "b");
                        File.WriteAllText(At("secret.md"), "s");
                        only.Expect(() => File.WriteAllText(At("a.md"), "a"), "Created", At("a.md"));
                        only.Expect(() => Directory.CreateDirectory(At("src")), "Created", At("src"));
                        only.Expect(() => File.WriteAllText(At("src/x.c"), "x"), "Created", At("src/x.c"));
                        only.Expect(() => File.WriteAllText(At("end.md"), "e"), "Created", At("end.md"));
                    }
                    string[] wanted = [At("a.md"), At("src"), At("src/x.c"), At("end.md")];
                    Require(only.All.All(change => wanted.Contains(change.Path)), "A path outside the only patterns, or a skipped one, was reported: " + Text(only.All));

                    // A pattern file speaks of its own folder, as a .gitignore does: beside the watched tree, it matches nothing in it.
                    var outside = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), TimeProvider.System);
                    using (WatchSource.Start([tree], [], [elsewhere], [], [], OperatingSystem.IsWindows(), outside))
                    {
                        Directory.CreateDirectory(At("cache"));
                        new Probe(outside).Expect(() => File.WriteAllText(At("cache/z.txt"), "z"), "Created", At("cache/z.txt"));
                    }
                }
                finally { DeleteTree(rules); }
            }
            finally { DeleteTree(tree); }
            return Task.CompletedTask;
        });

        await run("a watcher names the path that is missing, and on Windows the folder it cannot open or has lost", () =>
        {
            string tree = NewTree();
            try
            {
                string missing = Path.Combine(tree, "missing"), locked = Path.Combine(tree, "locked"), lost = Path.Combine(tree, "lost");
                var collector = new WatchChangeCollector(TimeSpan.FromMilliseconds(100), TimeProvider.System);
                Require(Refused(() => WatchSource.Start([tree, missing], [], [], [], [], OperatingSystem.IsWindows(), collector)) == "WatchPathNotFound: " + missing, "A missing path was not named");
                if (!OperatingSystem.IsWindows()) return Task.CompletedTask;

                // Windows only: the current user loses the right to list one folder, which the watcher needs to open it.
                Directory.CreateDirectory(locked);
                var folder = new DirectoryInfo(locked);
                DirectorySecurity security = folder.GetAccessControl();
                var deny = new FileSystemAccessRule(WindowsIdentity.GetCurrent().User!, FileSystemRights.ListDirectory, AccessControlType.Deny);
                security.AddAccessRule(deny);
                folder.SetAccessControl(security);
                try
                {
                    string refused = Refused(() => WatchSource.Start([tree, locked], [], [], [], [], true, collector));
                    Require(refused.StartsWith("WatchUnavailable: " + locked + ": ", StringComparison.Ordinal) && refused.Length > ("WatchUnavailable: " + locked + ": ").Length, "A folder that cannot be opened was not named: " + refused);
                }
                finally
                {
                    security.RemoveAccessRule(deny);
                    folder.SetAccessControl(security);
                }

                // Windows only: a watched folder that is removed ends its watcher, which says so.
                Directory.CreateDirectory(lost);
                using (WatchSource.Start([lost], [], [], [], [], true, collector))
                {
                    Directory.Delete(lost);
                    var waited = Stopwatch.StartNew();
                    while (collector.Failure is null && waited.Elapsed < TimeSpan.FromSeconds(20)) Thread.Sleep(10);
                }
                Require(collector.Failure is { } failure && failure.StartsWith(lost + ": ", StringComparison.Ordinal) && failure.Length > lost.Length + 2, "A lost folder was not reported: " + collector.Failure);
            }
            finally { DeleteTree(tree); }
            return Task.CompletedTask;
        });
    }

    /// <summary>Follows a collector while a case changes files: each expected change is awaited, and everything reported is kept.</summary>
    private sealed class Probe(WatchChangeCollector collector)
    {
        /// <summary>Every change reported so far, in order.</summary>
        internal List<WatchChange> All { get; } = [];

        /// <summary>Moves what the collector holds to <see cref="All"/>.</summary>
        internal void Drain() => All.AddRange(collector.Take("FileSystem").Changes);

        /// <summary>Changes the disk and waits, for twenty seconds at most, until the change it must cause is reported.</summary>
        internal void Expect(Action act, string kind, string path, string? oldPath = null)
        {
            Drain();
            int from = All.Count;
            act();
            var waited = Stopwatch.StartNew();
            while (true)
            {
                Drain();
                if (All.Skip(from).Any(change => change.Kind == kind && change.Path == path && change.OldPath == oldPath)) return;
                if (collector.Failure is { } failure) throw new InvalidOperationException("The watcher failed: " + failure);
                if (waited.Elapsed > TimeSpan.FromSeconds(20)) throw new InvalidOperationException($"No {kind} of {path} after twenty seconds, only: " + Text(All.Skip(from)));
                Thread.Sleep(10);
            }
        }
    }

    /// <summary>Creates an empty directory that one case owns.</summary>
    private static string NewTree()
    {
        string tree = Path.Combine(Path.GetTempPath(), "quiet-watch-source-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tree);
        return tree;
    }

    /// <summary>Removes a case directory; a file still held by a stopping watcher is left to the system.</summary>
    private static void DeleteTree(string tree)
    {
        try { Directory.Delete(tree, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
    }

    /// <summary>Lists changes for a failure message.</summary>
    private static string Text(IEnumerable<WatchChange> changes) => string.Join(" | ", changes.Select(change => change.OldPath is null ? $"{change.Kind} {change.Path}" : $"{change.Kind} {change.Path} from {change.OldPath}"));

    /// <summary>Returns the message of the refusal an action must raise.</summary>
    private static string Refused(Action action)
    {
        try { action(); }
        catch (InvalidOperationException error) { return error.Message; }
        throw new InvalidOperationException("The action was not refused");
    }

    /// <summary>A clock that cannot be read, so that a collector throws where it stamps a change.</summary>
    private sealed class BrokenClock : TimeProvider
    {
        /// <inheritdoc />
        public override long GetTimestamp() => throw new InvalidOperationException("no clock");
    }

    /// <summary>A clock that only the case moves.</summary>
    private sealed class Clock : TimeProvider
    {
        private long ticks;

        /// <summary>Wall-clock time of a clock that never moved.</summary>
        internal static DateTimeOffset Origin => new(2026, 12, 27, 0, 0, 0, TimeSpan.Zero);

        /// <inheritdoc />
        public override long TimestampFrequency => TimeSpan.TicksPerSecond;

        /// <inheritdoc />
        public override long GetTimestamp() => ticks;

        /// <inheritdoc />
        public override DateTimeOffset GetUtcNow() => Origin + TimeSpan.FromTicks(ticks);

        /// <summary>Moves the clock forward.</summary>
        internal void Advance(int milliseconds) => ticks += TimeSpan.FromMilliseconds(milliseconds).Ticks;
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
