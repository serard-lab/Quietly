using System.Collections;
using System.Diagnostics;
using System.Globalization;
using System.Management.Automation;
using Spectre.Console;
using Spectre.Console.Rendering;

namespace Quietly.Cmdlets;

/// <summary>Where a <see cref="QuietUiRenderer"/> draws. Swappable so tests and redirected output never touch
/// the real console (Strategy + Dependency Inversion — the seam that makes the renderer unit-testable).</summary>
public interface IUiSurface : IDisposable
{
    /// <summary>Renders one frame.</summary>
    /// <param name="spinnerGlyph">Current frame of the shared animated glyph.</param>
    /// <param name="header">Static lines set via <see cref="QuietUiRenderer.SetHeader"/>; empty when unset.</param>
    /// <param name="lanes">One entry per lane, insertion order; <see cref="LaneSnapshot.Key"/> is empty for the
    /// unnamed default lane (rendered without a key prefix) and the machine name otherwise.</param>
    void Draw(string spinnerGlyph, IReadOnlyList<string> header, IReadOnlyList<LaneSnapshot> lanes);
}

/// <summary>One lane's rendered state for a single <see cref="IUiSurface.Draw"/> call: its key (empty for the
/// unnamed default lane) and its most recent formatted line(s), most recent last.</summary>
public readonly record struct LaneSnapshot(string Key, IReadOnlyList<string> Lines);

/// <summary>Interactive surface: a thin render target wrapping one AnsiConsole <c>Live</c> session, running on
/// its own background thread (the blocking <c>Start</c> callback has to stay entered for the session's whole
/// lifetime). <see cref="Draw"/> rebuilds the Spectre renderable and calls <c>LiveDisplayContext.Refresh()</c>
/// from whichever thread calls it (the owning <see cref="QuietUiRenderer"/>'s timer thread).</summary>
public sealed class SpectreLiveSurface : IUiSurface
{
    private readonly object sync = new();
    private readonly ManualResetEventSlim started = new(false);
    private readonly ManualResetEventSlim stop = new(false);
    private readonly Thread thread;
    private readonly int minimumHeaderLines;
    private LiveDisplayContext? context;
    private Exception? startupError;

    /// <summary>Starts the background Live session and waits for it to attach. Rethrows synchronously if Spectre
    /// refuses a nested Live/Status/Progress session in this process.</summary>
    public SpectreLiveSurface() : this(1) { }

    /// <summary>Starts a live surface that preserves headings when lanes fill the viewport.</summary>
    /// <param name="minimumHeaderLines">Heading rows protected from overflowing lanes.</param>
    internal SpectreLiveSurface(int minimumHeaderLines)
    {
        this.minimumHeaderLines = minimumHeaderLines;
        // Stryker disable once all : the name only labels the thread in a debugger and the background flag only lets a process end with a surface never disposed; no frame depends on them
        thread = new Thread(Run) { IsBackground = true, Name = "QuietUiLive" };
        thread.Start();
        started.Wait();
        if (startupError is { } error) throw error;
    }

    private void Run()
    {
        try
        {
            AnsiConsole.Live(new Markup("")).Start(ctx =>
            {
                lock (sync) context = ctx;
                started.Set();
                stop.Wait();
            });
        }
        catch (Exception error)
        {
            startupError = error;
            started.Set();
        }
    }

    /// <inheritdoc />
    public void Draw(string spinnerGlyph, IReadOnlyList<string> header, IReadOnlyList<LaneSnapshot> lanes)
    {
        lock (sync)
        {
            if (context is null) return;
            // UpdateTarget redraws at once.
            context.UpdateTarget(Compose(spinnerGlyph, header, lanes));
        }
    }

    private IRenderable Compose(string spinnerGlyph, IReadOnlyList<string> header, IReadOnlyList<LaneSnapshot> lanes)
    {
        int width = Math.Max(1, AnsiConsole.Profile.Width - 1);
        int height = Math.Max(1, AnsiConsole.Profile.Height - 1);
        return new Rows(UiFrameLayout.Create(spinnerGlyph, header, lanes, width, height, minimumHeaderLines).Select(line => new Text(line)));
    }

    /// <summary>Ends the Live session; a later <see cref="Draw"/> is ignored instead of updating a finished session.</summary>
    public void Dispose()
    {
        lock (sync) context = null;
        stop.Set();
        thread.Join(TimeSpan.FromSeconds(2));
    }
}

/// <summary>Non-interactive fallback (redirected output): one plain line per committed line (`"[key] line"`,
/// or bare `"line"` for the default lane), no spinner, no cursor repositioning — chosen once at construction
/// via <c>AnsiConsole.Profile.Capabilities.Interactive</c>. Only emits a line when a lane's most recent text
/// actually changed since the previous Draw, so a silent lane never floods append-only output.</summary>
public sealed class AppendOnlySurface : IUiSurface
{
    private readonly Dictionary<string, string> last = new(StringComparer.Ordinal);
    private string[] lastHeader = [];
    private readonly Action<string> writeLine;

    /// <summary>Creates an append-only surface with an optional output sink for independent tests.</summary>
    /// <param name="writeLine">Plain-text sink, or the current Spectre console when omitted.</param>
    public AppendOnlySurface(Action<string>? writeLine = null) => this.writeLine = writeLine ?? AnsiConsole.WriteLine;

    /// <inheritdoc />
    public void Draw(string spinnerGlyph, IReadOnlyList<string> header, IReadOnlyList<LaneSnapshot> lanes)
    {
        if (!lastHeader.SequenceEqual(header))
        {
            foreach (string line in header) writeLine(line);
            lastHeader = header.ToArray();
        }
        foreach (LaneSnapshot lane in lanes)
        {
            if (lane.Lines.Count == 0) continue;
            string current = lane.Lines[^1];
            if (last.TryGetValue(lane.Key, out string? previous) && previous == current) continue;
            last[lane.Key] = current;
            writeLine(lane.Key.Length == 0 ? current : $"[{lane.Key}] {current}");
        }
    }

    /// <inheritdoc />
    public void Dispose() { }
}

/// <summary>
/// Owns the live frame for `-UI`: a shared spinner plus an ordered set of named "lanes", each holding its own
/// in-progress <c>current</c> line and its own <c>MaxLines</c>-deep scrolling <c>tail</c>. <see cref="Write"/>/
/// <see cref="NewLine"/> are the synchronous proxy a caller (PowerShell `-OnOutput`/`Execute`) invokes — they only
/// ever mutate the lanes dictionary under <see cref="sync"/> (Monitor Object) and return immediately.
/// <b>Who ticks</b>: this class owns a <see cref="System.Threading.Timer"/> (started in the constructor, 10/s,
/// stopped in <see cref="Dispose"/>) that is the ONLY thing that calls <see cref="IUiSurface.Draw"/> — on every
/// tick it takes <see cref="sync"/>, builds an immutable snapshot (next spinner frame, header, one
/// <see cref="LaneSnapshot"/> per lane) and releases the lock BEFORE calling <c>surface.Draw(...)</c>, so a slow
/// render never blocks a concurrent <see cref="Write"/>/<see cref="NewLine"/> call. This is the Active Object /
/// Half-Sync-Half-Async split: the synchronous layer (callback thread) only ever touches the guarded state; the
/// asynchronous layer (this timer) is the sole reader that turns it into frames, so <see cref="IUiSurface"/>
/// implementations (<see cref="SpectreLiveSurface"/>/<see cref="AppendOnlySurface"/>) need no loop of their own
/// — they just render whatever snapshot they are handed, synchronously, on the timer's thread. Never throws
/// back into the caller: a drawing failure is reported via the constructor's <c>logFailure</c> callback and
/// disables further rendering, exactly like a failing <c>-Listeners</c> entry — Ui is an observation channel,
/// never part of the business outcome.
/// </summary>
public sealed class QuietUiRenderer : IDisposable
{
    private const string DefaultLaneKey = "";
    private static readonly Spinner AnimatedGlyph = Spinner.Known.Dots;
    private readonly object sync = new();
    private readonly int maxLines;
    private readonly object renderSync = new();
    private readonly List<string> laneOrder = [];
    private readonly Dictionary<string, Lane> lanes = [];
    private readonly IUiSurface surface;
    private readonly Action<string, string, string> logFailure;
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private readonly System.Threading.Timer tickTimer;
    private readonly string[]? watchHeader;
    /// <summary>Completed Watch cycle: the lines under the Watch heading and the lanes, as they were masked when the cycle published them.</summary>
    private (string[] Body, IReadOnlyList<LaneSnapshot> Lanes) watchFrame = ([], []);
    private string[] header = [];
    private volatile bool failed;
    private volatile bool disposed;
    /// <summary>Masks one line of a redacted call; null outside a redaction.</summary>
    private volatile Func<string, string>? mask;
    /// <summary>True until a redacted call has read its command line: nothing is drawn before the values known in advance are registered.</summary>
    private volatile bool held;

    /// <summary>Accumulated time spent inside <see cref="IUiSurface.Draw"/>, in milliseconds.</summary>
    public double RenderMs { get; private set; }

    private sealed class Lane
    {
        public PSObject? Current;
        public readonly string[] Tail;
        public int Count;
        public int Head;
        public Lane(int maxLines) => Tail = new string[maxLines];
    }

    /// <param name="maxLines">Scrolling-history depth per lane; 1 reproduces the single always-latest-line dashboard.</param>
    /// <param name="surface">Render target; swappable for testing.</param>
    /// <param name="logFailure">Reports a non-fatal rendering failure (code, phase, message) without throwing.</param>
    public QuietUiRenderer(int maxLines, IUiSurface surface, Action<string, string, string> logFailure)
        : this(maxLines, surface, logFailure, null) { }

    /// <summary>Creates a renderer that can hold a completed Watch frame while the next one is being prepared.</summary>
    /// <param name="maxLines">History depth per lane within a cycle.</param>
    /// <param name="surface">Render target.</param>
    /// <param name="logFailure">Reports a non-fatal rendering failure.</param>
    /// <param name="watchHeader">Persistent Watch heading, or null for the ordinary live dashboard.</param>
    /// <param name="redacted">True for the dashboard of a redacted call, which draws nothing until <see cref="Redact"/> gives it the masks.</param>
    internal QuietUiRenderer(int maxLines, IUiSurface surface, Action<string, string, string> logFailure, string[]? watchHeader, bool redacted = false)
    {
        if (maxLines <= 0) throw new ArgumentOutOfRangeException(nameof(maxLines), "MaxLinesMustBePositive");
        this.maxLines = maxLines;
        this.surface = surface;
        this.logFailure = logFailure;
        this.watchHeader = watchHeader;
        held = redacted;
        tickTimer = new System.Threading.Timer(_ => Tick(), null, TimeSpan.Zero, TimeSpan.FromMilliseconds(100));
    }

    /// <summary>Gives the dashboard the masks of a redacted call and lets it draw. From then on each frame shows every line, the
    /// lines committed earlier included, as the values registered so far leave it. A Watch gives the masks of each cycle in turn.</summary>
    /// <param name="hide">Masks one line with the values of the call tree; called on the drawing thread.</param>
    internal void Redact(Func<string, string> hide)
    {
        mask = hide;
        held = false;
    }

    /// <summary>The lines as the redaction leaves them; the lines themselves outside a redaction.</summary>
    private string[] Hide(IEnumerable<string> lines) => mask is { } hide ? [.. lines.Select(hide)] : [.. lines];

    /// <summary>The lanes as the redaction leaves them, their keys included: a key can be a name the caller redacts.</summary>
    private IReadOnlyList<LaneSnapshot> Hide(IReadOnlyList<LaneSnapshot> shown) =>
        mask is { } hide ? [.. shown.Select(lane => new LaneSnapshot(hide(lane.Key), [.. lane.Lines.Select(hide)]))] : shown;

    /// <summary>Replaces the completed Watch frame and clears per-cycle staging, so removed lanes disappear.</summary>
    /// <param name="status">Time and outcome of the completed cycle.</param>
    /// <param name="preview">Bounded fallback lines when the cycle did not supply its own lanes.</param>
    internal void PublishWatchFrame(string status, Func<string[]> preview)
    {
        IReadOnlyList<LaneSnapshot> snapshot;
        string[] body;
        lock (sync)
        {
            // A completed frame keeps the masks of its own cycle: the next cycle registers its values again, and until then knows none.
            snapshot = Hide(SnapshotLanes());
            body = Hide([status, .. header]);
            header = [];
            lanes.Clear();
            laneOrder.Clear();
        }
        if (snapshot.Count == 0) body = [.. body, .. Hide(preview())];
        lock (sync) watchFrame = (body, snapshot);
    }

    /// <summary>Sets the static lines drawn above the lanes (e.g. Vagrantfile path, provider mode); replaces any previous header.</summary>
    public void SetHeader(IEnumerable<string> lines) { lock (sync) { header = lines.ToArray(); } }

    /// <summary>Updates the line currently being composed for a lane (default lane when <paramref name="key"/> is
    /// omitted); creates the lane in arrival order if unseen. Picked up by the next redraw.</summary>
    public void Write(object? evt, string key = DefaultLaneKey) { lock (sync) { LaneFor(key).Current = AsPSObject(evt); } }

    /// <summary>Commits the given lane's current line into ITS OWN scrolling tail (oldest entry dropped past
    /// MaxLines) and starts a fresh blank current line — only that lane is affected.</summary>
    public void NewLine(string key = DefaultLaneKey)
    {
        lock (sync)
        {
            Lane lane = LaneFor(key);
            Push(lane, Format(lane.Current, key));
            lane.Current = null;
        }
    }

    private Lane LaneFor(string key)
    {
        if (!lanes.TryGetValue(key, out Lane? lane))
        {
            lane = new Lane(maxLines);
            lanes[key] = lane;
            laneOrder.Add(key);
        }
        return lane;
    }

    private static void Push(Lane lane, string line)
    {
        lane.Tail[lane.Head] = line;
        lane.Head = (lane.Head + 1) % lane.Tail.Length;
        if (lane.Count < lane.Tail.Length) lane.Count++;
    }

    private static IEnumerable<string> ReadTail(Lane lane)
    {
        int start = lane.Count < lane.Tail.Length ? 0 : lane.Head;
        // A range, not a counting loop: a loop that never ended would fill the memory of the host with one frame.
        return Enumerable.Range(start, lane.Count).Select(index => lane.Tail[index % lane.Tail.Length]);
    }

    private void Tick()
    {
        lock (renderSync)
        {
            if (failed || disposed) return;
            DrawFrame();
        }
    }

    /// <summary>Draws one serialized snapshot, including the final frame after the timer has drained.</summary>
    private void DrawFrame()
    {
        // A redacted call that never read its command line shows nothing, its last frame included.
        if (held) return;
        var watch = new Stopwatch();
        // The snapshot is taken inside the guard too: this runs on the timer's thread, where an exception ends the process.
        try
        {
            string glyph;
            string[] snapshotHeader;
            IReadOnlyList<LaneSnapshot> snapshotLanes;
            lock (sync)
            {
                glyph = AnimatedGlyph.Frames[FrameAt(clock.ElapsedMilliseconds)];
                // The Watch heading holds the command line: it follows the masks of the running cycle, above the frame of the last one.
                (snapshotHeader, snapshotLanes) = watchHeader is null ? (Hide(header), Hide(SnapshotLanes())) : ([.. Hide(watchHeader), .. watchFrame.Body], watchFrame.Lanes);
            }
            watch.Start();
            surface.Draw(glyph, snapshotHeader, snapshotLanes);
        }
        catch (Exception error) { failed = true; logFailure("UiRenderFailed", "Ui", error.Message); }
        finally { RenderMs += watch.Elapsed.TotalMilliseconds; }
    }

    /// <summary>Picks the spinner frame shown after the given running time.</summary>
    /// <param name="elapsedMs">Milliseconds since the renderer started.</param>
    /// <returns>The index of the frame, which advances once per spinner interval and wraps after the last frame.</returns>
    internal static int FrameAt(long elapsedMs) => (int)(elapsedMs / (long)AnimatedGlyph.Interval.TotalMilliseconds % AnimatedGlyph.Frames.Count);

    /// <summary>Copies the current lane histories into a frame. The caller holds the state lock.</summary>
    private IReadOnlyList<LaneSnapshot> SnapshotLanes()
    {
        var snapshot = new List<LaneSnapshot>(laneOrder.Count);
        foreach (string key in laneOrder)
        {
            Lane lane = lanes[key];
            var lines = new List<string>(ReadTail(lane));
            if (lane.Current is not null) lines.Add(Format(lane.Current, key));
            lines.RemoveRange(0, Math.Max(0, lines.Count - maxLines));
            snapshot.Add(new LaneSnapshot(key, lines));
        }
        return snapshot;
    }

    private static PSObject? AsPSObject(object? value) => value is null ? null : PSObject.AsPSObject(value);

    private static object? Unwrap(object? value) => value is PSObject wrapped ? wrapped.BaseObject : value;

    private static string? FormatTimestamp(object? value) => Unwrap(value) switch
    {
        DateTimeOffset dto => dto.ToLocalTime().ToString("HH:mm:ss", CultureInfo.InvariantCulture),
        DateTime dt => dt.ToString("HH:mm:ss", CultureInfo.InvariantCulture),
        _ => null,
    };

    /// <summary>Tolerant `[date][level][stage] content` mapping; never throws on an unexpected shape. Omits a
    /// redundant leading `[Machine]` bracket when the event's Machine matches the lane's own key, since the lane
    /// prefix already shows it.</summary>
    private static string Format(PSObject? evt, string laneKey)
    {
        if (evt is null) return "";
        try
        {
            string date = FormatTimestamp(evt.Properties["Timestamp"]?.Value) ?? DateTime.Now.ToString("HH:mm:ss", CultureInfo.InvariantCulture);
            string? machine = Unwrap(evt.Properties["Machine"]?.Value) as string;
            string machinePart = machine is { Length: > 0 } && !string.Equals(machine, laneKey, StringComparison.Ordinal) ? $"[{machine}]" : "";
            if (evt.Properties["Provisioner"]?.Value is { } provisionerValue)
            {
                string provisioner = InvariantText.Of(Unwrap(provisionerValue));
                return $"[{date}][provision]{machinePart} Running provisioner: {provisioner}".TrimEnd();
            }
            if (evt.Properties["Type"]?.Value is { } typeValue && evt.Properties["Fields"]?.Value is { } fieldsValue)
            {
                string type = InvariantText.Of(Unwrap(typeValue));
                object?[] values = Unwrap(fieldsValue) is IEnumerable sequence and not string ? sequence.Cast<object?>().ToArray() : [];
                string content = string.Join(" ", values.Select(v => Convert.ToString(Unwrap(v), CultureInfo.InvariantCulture)));
                return $"[{date}][{type}]{machinePart} {content}".TrimEnd();
            }
            if (evt.Properties["Stream"]?.Value is { } streamValue && evt.Properties["Text"]?.Value is { } textValue)
            {
                string stream = InvariantText.Of(Unwrap(streamValue));
                string text = InvariantText.Of(Unwrap(textValue));
                return $"[{date}][{stream}]{machinePart} {text}".TrimEnd();
            }
            return $"[{date}]{machinePart} {Convert.ToString(evt.BaseObject, CultureInfo.InvariantCulture)}".TrimEnd();
        }
        catch { return ""; }
    }

    /// <inheritdoc />
    public void Dispose()
    {
        lock (sync)
        {
            if (disposed) return;
            disposed = true;
        }
        // Stryker disable once Statement : a tick that still fires after disposal returns at once on the disposed flag, so stopping the timer only saves those wake-ups
        tickTimer.DisposeAsync().AsTask().GetAwaiter().GetResult();
        lock (renderSync)
        {
            if (!failed) DrawFrame();
            try { surface.Dispose(); }
            catch (Exception error) { logFailure("UiRenderFailed", "Ui", error.Message); }
        }
    }
}
