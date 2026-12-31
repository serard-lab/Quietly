using Quietly.Cmdlets;

/// <summary>Contract, property and fuzz cases for <see cref="QuietUiRenderer"/>, driven directly against the real
/// class with a <see cref="RecordingSurface"/> test double standing in for <see cref="IUiSurface"/> -- no
/// PowerShell runspace, no real console or Spectre.Console session is ever touched by this file.</summary>
internal static class UiRendererCases
{
    /// <summary>Fixed seed retained so any failing generated sequence can be replayed deterministically.</summary>
    private const int Seed = 20261108;

    /// <summary>Runs every renderer case.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("Watch replaces a completed Spectre frame and drops stale lanes", () =>
        {
            var surface = new RecordingSurface();
            using var renderer = new QuietUiRenderer(1, surface, (_, _, _) => { }, ["Watch git status"]);
            renderer.SetHeader(["Branch: main"]);
            renderer.Write("été.txt", "entry:01");
            renderer.PublishWatchFrame("first pass", () => throw new InvalidOperationException("Unexpected fallback"));
            renderer.SetHeader(["Branch: main"]);
            renderer.Write("Clean working tree", "summary");
            renderer.PublishWatchFrame("second pass", () => throw new InvalidOperationException("Unexpected fallback"));
            renderer.Dispose();
            var frame = Last(surface.DrawCalls);
            Require(frame.Header.SequenceEqual(["Watch git status", "second pass", "Branch: main"]), "Watch heading was not replaced");
            Require(frame.Lanes.Single().Key == "summary" && frame.Lanes.Single().Lines.Single().Contains("Clean working tree"),
                "A stale Watch lane survived or the current result disappeared");
            var lanes = Enumerable.Repeat(frame.Lanes.Single(), 12).ToArray();
            var rows = UiFrameLayout.Create("*", frame.Header, lanes, 80, 6, 4);
            Require(rows.Contains("Branch: main") && rows.Any(row => row.Contains("Clean working tree")),
                "Overflowing lanes hid the Watch heading or working-tree summary");
            return Task.CompletedTask;
        });
        await run("a lane clears on a null event and reads wrapped and plain event members alike", () =>
        {
            var surface = new RecordingSurface();
            using var renderer = new QuietUiRenderer(2, surface, (_, _, _) => { }, ["Watch members"]);
            var wrapped = new System.Management.Automation.PSObject();
            wrapped.Properties.Add(new System.Management.Automation.PSNoteProperty("Stream", System.Management.Automation.PSObject.AsPSObject("stdout")));
            wrapped.Properties.Add(new System.Management.Automation.PSNoteProperty("Text", "wrapped-text"));
            wrapped.Properties.Add(new System.Management.Automation.PSNoteProperty("Machine", System.Management.Automation.PSObject.AsPSObject("box")));
            renderer.Write(wrapped, "wrapped");
            renderer.Write("gone", "cleared");
            renderer.Write(null, "cleared");
            renderer.PublishWatchFrame("pass", () => throw new InvalidOperationException("Unexpected fallback"));
            renderer.Dispose();
            var frame = Last(surface.DrawCalls);
            string lines = string.Join("|", frame.Lanes.SelectMany(lane => lane.Lines));
            Require(lines.Contains("[stdout][box] wrapped-text", StringComparison.Ordinal) && !lines.Contains("gone", StringComparison.Ordinal), "Lanes: " + lines);
            return Task.CompletedTask;
        });
        await run("live viewport layout bounds Unicode rows and retains identity across resize and malformed text", () =>
        {
            var method = typeof(QuietUiRenderer).Assembly.GetType("Quietly.Cmdlets.UiFrameLayout")!
                .GetMethod("Create", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic)!;
            string[] header = ["Project: Quietly Core | Task: smoke", "C:/workspace/" + new string('x', 150), "C:/module"];
            var random = new Random(20261109);
            for (int iteration = 0; iteration < 200; iteration++)
            {
                int width = random.Next(12, 140), height = random.Next(4, 35);
                string payload = new string('x', random.Next(1, 200)) + "été 漢🙂 e\u0301\u001b[31m\n\r\0\ud800";
                LaneSnapshot[] lanes = Enumerable.Range(0, random.Next(1, 12)).Select(i => new LaneSnapshot("m" + i, [payload, payload])).ToArray();
                var rows = (string[])method.Invoke(null, ["*", header, lanes, width, height, 1])!;
                Require(rows.Length <= height && rows.Length > 0, $"Height exceeded: seed=20261109 iteration={iteration}");
                Require(rows[0].StartsWith("Project:", StringComparison.Ordinal) || rows[0].StartsWith("P:", StringComparison.Ordinal), "Project identity disappeared");
                Require(rows[0].Contains("Task:", StringComparison.Ordinal) || rows[0].Contains(" T:", StringComparison.Ordinal), "Task identity disappeared");
                foreach (string row in rows)
                {
                    int cells = row.EnumerateRunes().Sum(rune => System.Text.Rune.GetUnicodeCategory(rune) is System.Globalization.UnicodeCategory.NonSpacingMark or System.Globalization.UnicodeCategory.Format ? 0 : rune.Value is >= 0x1100 and <= 0x115f or >= 0x2e80 and <= 0xa4cf or >= 0x1f300 and <= 0x1faff ? 2 : 1);
                    Require(cells <= width, $"Width exceeded: seed=20261109 iteration={iteration} width={width} row={row}");
                    Require(!row.Any(char.IsControl) && !row.Contains('\ud800'), "Terminal controls or malformed UTF-16 survived");
                }
            }
            return Task.CompletedTask;
        });
        await run("live layout rows match a literal oracle at the edges of the viewport", () =>
        {
            LaneSnapshot Lane(string key, params string[] lines) => new(key, lines);
            void Rows(string name, string[] header, LaneSnapshot[] lanes, int width, int height, int minimum, string[] expected)
            {
                string[] rows = UiFrameLayout.Create("*", header, lanes, width, height, minimum);
                Require(rows.SequenceEqual(expected), name + ": [" + string.Join("|", rows) + "]");
            }
            Rows("an empty frame shows its glyph", [], [], 10, 3, 0, ["*"]);
            Rows("one row of room shows one lane and no overflow row", ["H"], [Lane("a", "x1", "x2"), Lane("b", "y")], 20, 2, 1, ["H", "* [a] x2"]);
            Rows("the default lane without lines shows its bare glyph", [], [Lane("")], 10, 2, 0, ["* "]);
            Rows("hidden lanes are counted on a row of their own", ["H"], [Lane("a", "a1"), Lane("b", "b1"), Lane("c", "c1")], 30, 3, 1, ["H", "* [a] a1", "… 2 more lanes"]);
            Rows("a narrow heading is clipped, not compacted", ["Project: A | Task: B"], [], 10, 1, 1, ["Project: …"]);
            Rows("a heading without a task is clipped", ["abcdefghijkl"], [], 5, 1, 1, ["abcd…"]);
            Rows("a wide enough heading compacts both parts", ["Project: Quietly Core | Task: smoke-test-long"], [], 20, 1, 1, ["P:QC Core T:smoke-t…"]);
            string[] headers = ["H0", "H1", "H2"];
            LaneSnapshot[] Lanes(int count) => Enumerable.Range(0, count).Select(i => Lane("l" + i, "x")).ToArray();
            Rows("the protected heading rows give way to one lane and the overflow row", headers, Lanes(3), 40, 4, 2, ["H0", "H1", "* [l0] x", "… 2 more lanes"]);
            Rows("a protected heading never takes the last row", headers, Lanes(3), 40, 2, 2, ["H0", "* [l0] x"]);
            Rows("a single lane leaves the rest of the rows to the heading", headers, Lanes(1), 40, 4, 1, ["H0", "H1", "H2", "* [l0] x"]);
            Rows("an unprotected heading keeps the rows the lanes leave", headers, Lanes(5), 40, 4, 0, ["H0", "* [l0] x", "* [l1] x", "… 3 more lanes"]);
            Rows("only the first heading line is compacted", ["H", "Project: Alpha | Task: Beta-long-name"], [], 20, 2, 2, ["H", "Project: Alpha | Ta…"]);
            Rows("hidden lanes show one line each beside the overflow row", [], [Lane("a", "a1", "a2", "a3"), Lane("b", "b1"), Lane("c", "c1")], 30, 2, 0, ["* [a] a3", "… 2 more lanes"]);
            Rows("a lane alone uses every row for its history", [], [Lane("a", "a1", "a2", "a3")], 30, 3, 0, ["* [a] a1", "* [a] a2", "* [a] a3"]);
            Rows("a long lane key is clipped to a third of the width", [], [Lane("abcdefghij", "x")], 30, 1, 0, ["* [abcdef… x"]);
            Rows("a heading of exactly the width is kept whole", ["Project: A | Task: B"], [], 20, 1, 1, ["Project: A | Task: B"]);
            Rows("a heading that starts with the task compacts an empty project", [" | Task: something-long"], [], 12, 1, 1, ["P: T:som…"]);
            Rows("the task gets the width the project leaves", ["Project: A | Task: abcdefghijkl"], [], 20, 1, 1, ["P:A T:abcdefg…"]);
            Rows("terminal commands are removed and control characters become spaces", ["a\u001b[31mb\tc"], [], 10, 1, 1, ["ab c"]);
            return Task.CompletedTask;
        });
        await run("append-only output retains a late header and emits changed lane text without escape sequences", () =>
        {
            var lines = new List<string>();
            using var surface = new AppendOnlySurface(lines.Add);
            surface.Draw("*", [], [new LaneSnapshot("empty", [])]);
            surface.Draw("*", ["project", "workspace"], [new LaneSnapshot("web", ["ready"])]);
            surface.Draw("*", ["project", "workspace"], [new LaneSnapshot("web", ["ready"])]);
            surface.Draw("*", ["replacement"], [new LaneSnapshot("web", ["done"])]);
            Require(lines.SequenceEqual(["project", "workspace", "[web] ready", "replacement", "[web] done"]), "Late header, deduplication or plain output changed");
            Require(lines.All(line => !line.Contains('\u001b')), "Append-only output contains cursor controls");
            return Task.CompletedTask;
        });
        await run("Format never throws and produces the documented [date]... shape for every known event kind", () =>
        {
            foreach (var (evt, key, pattern, description) in new (object Evt, string Key, string Pattern, string Description)[]
            {
                (new { Timestamp = DateTimeOffset.FromUnixTimeSeconds(1700000000), Machine = "web", Type = "ui", Fields = new object[] { "detail", "some output" } },
                    "", @"^\[\d{2}:\d{2}:\d{2}\]\[ui\]\[web\] detail some output$", "generic Vagrant event"),
                (new { Kind = "ProvisionerStarted", Machine = "web", Provisioner = "shell", Timestamp = DateTimeOffset.FromUnixTimeSeconds(1700000001) },
                    "", @"^\[\d{2}:\d{2}:\d{2}\]\[provision\]\[web\] Running provisioner: shell$", "ProvisionerStarted synthetic event"),
                (new { Stream = "stdout", Text = "raw native text" },
                    "", @"^\[\d{2}:\d{2}:\d{2}\]\[stdout\] raw native text$", "raw -OnOutput {Stream;Text} shape"),
                (42, "", @"^\[\d{2}:\d{2}:\d{2}\] 42$", "totally unexpected scalar"),
            })
            {
                var (surface, renderer) = NewRenderer(1);
                renderer.Write(evt, key);
                renderer.NewLine(key);
                renderer.Dispose();
                string line = Last(surface.DrawCalls).Lanes.Single(l => l.Key == key).Lines.Single();
                Require(System.Text.RegularExpressions.Regex.IsMatch(line, pattern), $"{description}: expected pattern {pattern}, observed '{line}'");
            }
            return Task.CompletedTask;
        });

        await run("Format swallows an event whose own ToString throws, returning an empty line rather than propagating", () =>
        {
            var (surface, renderer) = NewRenderer(1);
            renderer.Write(new ThrowingToString());
            renderer.NewLine();
            renderer.Dispose();
            string line = Last(surface.DrawCalls).Lanes.Single(l => l.Key == "").Lines.Single();
            Require(line == "", "A throwing event's ToString leaked into the formatted line instead of yielding an empty one: '" + line + "'");
            return Task.CompletedTask;
        });

        await run("the default lane's tail is a correct MaxLines-deep FIFO, including the MaxLines=1 default", () =>
        {
            foreach (int maxLines in new[] { 1, 3 })
            {
                var (surface, renderer) = NewRenderer(maxLines);
                for (int i = 0; i < 5; i++) { renderer.Write(Marker(i)); renderer.NewLine(); }
                renderer.Dispose();
                string[] lines = Last(surface.DrawCalls).Lanes.Single(l => l.Key == "").Lines.Select(MarkerSuffix).ToArray();
                string[] expected = Enumerable.Range(Math.Max(0, 5 - maxLines), Math.Min(5, maxLines)).Select(i => "m" + i).ToArray();
                Require(lines.Length == expected.Length && lines.SequenceEqual(expected), $"MaxLines={maxLines}: expected tail [{string.Join(",", expected)}], observed [{string.Join(",", lines)}]");
            }
            return Task.CompletedTask;
        });

        await run("lanes (multi-machine dashboard): a write to one lane never disturbs another lane, and lane order follows first-write arrival order", () =>
        {
            var (surface, renderer) = NewRenderer(1);
            renderer.Write(Marker(1), "machine-00");
            renderer.Write(Marker(2), "machine-01");
            renderer.Write(Marker(3), "machine-00"); // overwrites machine-00's still-uncommitted Current; machine-01 untouched
            renderer.Dispose();
            var lanes = Last(surface.DrawCalls).Lanes.ToArray();
            Require(lanes.Length == 2 && lanes[0].Key == "machine-00" && lanes[1].Key == "machine-01",
                "Lane order did not follow first-write arrival order: " + string.Join(",", lanes.Select(l => l.Key)));
            Require(MarkerSuffix(lanes[0].Lines.Single()) == "m3", "machine-00's lane was not overwritten by its own later write: " + lanes[0].Lines.Single());
            Require(MarkerSuffix(lanes[1].Lines.Single()) == "m2", "machine-01's lane was disturbed by a write to a different lane: " + lanes[1].Lines.Single());
            return Task.CompletedTask;
        });

        await run("a lane that is never NewLine-d always shows its latest Current line, never a blank one (the dashboard-without-NewLine usage)", () =>
        {
            var (surface, renderer) = NewRenderer(1);
            renderer.Write(Marker(7), "machine-00");
            renderer.Dispose();
            Require(MarkerSuffix(Last(surface.DrawCalls).Lanes.Single().Lines.Single()) == "m7", "A lane with only a pending Current (never committed via NewLine) rendered blank instead of its latest line");
            return Task.CompletedTask;
        });

        await run("the default lane renders without a [key] prefix in its own formatted content", () =>
        {
            var (surface, renderer) = NewRenderer(1);
            renderer.Write(new { Stream = "stdout", Text = "x" });
            renderer.NewLine();
            renderer.Dispose();
            var lane = Last(surface.DrawCalls).Lanes.Single();
            Require(lane.Key == "", "Default lane key was not empty: '" + lane.Key + "'");
            Require(!lane.Lines.Single().Contains("[]"), "Default lane line unexpectedly carried an empty machine bracket");
            return Task.CompletedTask;
        });

        await run("Format omits a redundant [Machine] bracket exactly when the event's Machine matches the lane's own key", () =>
        {
            var (surface, renderer) = NewRenderer(1);
            var evt = new { Timestamp = DateTimeOffset.FromUnixTimeSeconds(1700000000), Machine = "web", Type = "ui", Fields = new object[] { "detail", "x" } };
            renderer.Write(evt, "web");
            renderer.NewLine("web");
            renderer.Write(evt, "other-lane");
            renderer.NewLine("other-lane");
            renderer.Dispose();
            var lanes = Last(surface.DrawCalls).Lanes.ToArray();
            string sameKeyLine = lanes.Single(l => l.Key == "web").Lines.Single();
            string differentKeyLine = lanes.Single(l => l.Key == "other-lane").Lines.Single();
            Require(!sameKeyLine.Contains("[web]"), "Redundant [Machine] bracket was shown although the lane key already names the same machine: " + sameKeyLine);
            Require(differentKeyLine.Contains("[web]"), "Machine bracket was omitted although the lane key differs from the event's Machine: " + differentKeyLine);
            return Task.CompletedTask;
        });

        await run("SetHeader replaces the previous header and the replacement persists across later draws without being re-set", () =>
        {
            var surface = new RecordingSurface();
            using var renderer = new QuietUiRenderer(1, surface, (_, _, _) => { });
            renderer.SetHeader(["first"]);
            Require(WaitForHeader(surface, ["first"]), "Header 'first' was never drawn");
            renderer.SetHeader(["second", "line"]);
            Require(WaitForHeader(surface, ["second", "line"]), "Replaced header 'second/line' was never drawn");
            int countAfterReplace = surface.DrawCalls.Count;
            // No further SetHeader call: the next draw(s) must still show the replaced header, never reverting to 'first'.
            Require(WaitForDrawCountAbove(surface, countAfterReplace) > countAfterReplace, "No further draw observed to confirm header persistence");
            Require(surface.DrawCalls[^1].Header.SequenceEqual(["second", "line"]), "Header did not persist to a later draw without being re-set: " + string.Join(",", surface.DrawCalls[^1].Header));
            return Task.CompletedTask;
        });

        await run("Dispose calls IUiSurface.Dispose exactly once, is idempotent, and a Draw failure is caught, logged and stops further rendering without ever propagating", () =>
        {
            var surface = new RecordingSurface { ThrowOnDraw = true };
            var failures = new List<(string Code, string Component, string Message)>();
            var renderer = new QuietUiRenderer(1, surface, (code, component, message) => failures.Add((code, component, message)));
            renderer.Write(Marker(1));
            renderer.Dispose();
            renderer.Dispose(); // idempotent: must not throw, must not draw or dispose the surface again
            Require(surface.DrawCalls.Count == 0, "A throwing Draw call was still recorded as a successful draw");
            Require(surface.DisposeCount == 1, "IUiSurface.Dispose was not called exactly once: " + surface.DisposeCount);
            // At least one failure is guaranteed (Dispose's own final Tick, if nothing else); the background timer
            // racing a near-simultaneous explicit Tick is a narrow, benign window, not asserted away here.
            Require(failures.Count >= 1 && failures.All(f => f.Code == "UiRenderFailed" && f.Component == "Ui"), "Draw failure was not reported via logFailure with the expected code/component: " + failures.Count);
            return Task.CompletedTask;
        });

        await run("the Spectre live surface draws into the console, refuses a nested session and ignores draws after disposal", () =>
        {
            var previous = Spectre.Console.AnsiConsole.Console;
            var buffer = new StringWriter();
            try
            {
                Spectre.Console.AnsiConsole.Console = Spectre.Console.AnsiConsole.Create(new Spectre.Console.AnsiConsoleSettings
                {
                    Ansi = Spectre.Console.AnsiSupport.Yes,
                    Interactive = Spectre.Console.InteractionSupport.Yes,
                    Out = new Spectre.Console.AnsiConsoleOutput(buffer),
                    // Default enrichers turn a CI host (GITHUB_ACTIONS, TF_BUILD...) non-interactive and would override Interactive.
                    Enrichment = new Spectre.Console.ProfileEnrichment { UseDefaultEnrichers = false },
                });
                var surface = new SpectreLiveSurface();
                try
                {
                    surface.Draw("*", ["live heading"], [new LaneSnapshot("web", ["live lane"])]);
                    Require(buffer.ToString().Contains("live heading"), "A draw was not refreshed before disposal: " + buffer);
                    string nested = "";
                    try { using var second = new SpectreLiveSurface(); }
                    catch (InvalidOperationException error) { nested = error.Message; }
                    Require(nested.Length != 0, "A nested Live session was not refused");
                }
                finally { surface.Dispose(); }
                surface.Draw("*", ["after disposal"], []);
                string written = buffer.ToString();
                Require(written.Contains("live heading") && written.Contains("[web] live lane"), "The live frame was not drawn: " + written);
                Require(!written.Contains("after disposal"), "A draw after disposal reached the console");
                buffer.GetStringBuilder().Clear();
                new SpectreLiveSurface().Dispose();
                string blank = System.Text.RegularExpressions.Regex.Replace(buffer.ToString(), @"\x1B\[[0-9;?]*[A-Za-z]", "");
                Require(!blank.Any(char.IsLetterOrDigit), "A live surface without a draw wrote text: " + blank);
                buffer.GetStringBuilder().Clear();
                Spectre.Console.AnsiConsole.Console.Profile.Width = 20;
                Spectre.Console.AnsiConsole.Console.Profile.Height = 5;
                using (var small = new SpectreLiveSurface())
                    small.Draw("*", ["abcdefghijklmnopqrstuvwxyz0123", "row2", "row3", "row4", "row5"], []);
                Require(buffer.ToString().Contains("abcdefghijklmnopqr…") && buffer.ToString().Contains("row4") && !buffer.ToString().Contains("row5"),
                    "The frame did not keep one column and one row of the viewport free: " + buffer);
                buffer.GetStringBuilder().Clear();
                using (var plain = new AppendOnlySurface()) plain.Draw("*", [], [new LaneSnapshot("", ["bare line"])]);
                Require(buffer.ToString().Contains("bare line") && !buffer.ToString().Contains("[]"), "The default sink did not print the bare default lane: " + buffer);
            }
            finally { Spectre.Console.AnsiConsole.Console = previous; }
            return Task.CompletedTask;
        });

        await run("the Spectre live surface is attached when its constructor returns", () =>
        {
            var previous = Spectre.Console.AnsiConsole.Console;
            using var returned = new ManualResetEventSlim(false);
            var output = new HeldWriter(returned);
            try
            {
                Spectre.Console.AnsiConsole.Console = Spectre.Console.AnsiConsole.Create(new Spectre.Console.AnsiConsoleSettings
                {
                    Ansi = Spectre.Console.AnsiSupport.Yes,
                    Interactive = Spectre.Console.InteractionSupport.Yes,
                    Out = new Spectre.Console.AnsiConsoleOutput(output),
                    Enrichment = new Spectre.Console.ProfileEnrichment { UseDefaultEnrichers = false },
                });
                using (new SpectreLiveSurface()) returned.Set();
                Require(output.Early == false, "The constructor did not wait for its session: " + (output.Early is null ? "the session wrote nothing" : "it returned first"));
            }
            finally { Spectre.Console.AnsiConsole.Console = previous; }
            return Task.CompletedTask;
        });

        await run("the renderer refuses no history, falls back to a preview, trims a full tail and formats every tolerated event shape", () =>
        {
            string refused = "";
            try { using var invalid = new QuietUiRenderer(0, new RecordingSurface(), (_, _, _) => { }); }
            catch (ArgumentOutOfRangeException error) { refused = error.Message; }
            Require(refused.StartsWith("MaxLinesMustBePositive", StringComparison.Ordinal), "A zero history depth was accepted: " + refused);

            var watchSurface = new RecordingSurface();
            using (var watch = new QuietUiRenderer(1, watchSurface, (_, _, _) => { }, ["Watch"]))
                watch.PublishWatchFrame("empty pass", () => ["preview line"]);
            Require(Last(watchSurface.DrawCalls).Header.SequenceEqual(["Watch", "empty pass", "preview line"]), "An empty Watch cycle did not show its preview");

            var (surface, renderer) = NewRenderer(2);
            renderer.Write(Marker(1)); renderer.NewLine();
            renderer.Write(Marker(2)); renderer.NewLine();
            renderer.Write(System.Management.Automation.PSObject.AsPSObject(Marker(3)));
            renderer.NewLine("blank");
            renderer.Write(new { Timestamp = new DateTime(2026, 1, 2, 3, 4, 5), Text = "dated" }, "local");
            renderer.Write(new { Provisioner = new NullText() }, "provisioner");
            renderer.Write(new { Type = "ui" }, "type-only");
            renderer.Write(new { Type = new NullText(), Fields = "not a list" }, "fields-text");
            renderer.Write(new { Type = "ui", Fields = 5 }, "fields-scalar");
            renderer.Write(new { Stream = "stdout" }, "stream-only");
            renderer.Write(new { Stream = new NullText(), Text = new NullText() }, "null-text");
            renderer.Dispose();
            var lanes = Last(surface.DrawCalls).Lanes.ToDictionary(lane => lane.Key, lane => lane.Lines.ToArray());
            Require(lanes[""].Select(MarkerSuffix).SequenceEqual(["m2", "m3"]), "A full tail plus the current line was not trimmed to two lines: " + string.Join(",", lanes[""]));
            Require(lanes["blank"].SequenceEqual([""]), "A line committed without a write was not blank");
            Require(lanes["local"].Single().StartsWith("[03:04:05]", StringComparison.Ordinal), "A DateTime timestamp was not used: " + lanes["local"].Single());
            Require(lanes["provisioner"].Single().EndsWith("[provision] Running provisioner:", StringComparison.Ordinal), "A null provisioner text was not empty: " + lanes["provisioner"].Single());
            Require(lanes["type-only"].Single().EndsWith("{ Type = ui }", StringComparison.Ordinal), "A type without fields was not the fallback: " + lanes["type-only"].Single());
            Require(lanes["fields-text"].Single().EndsWith("[]", StringComparison.Ordinal), "Text fields were not dropped: " + lanes["fields-text"].Single());
            Require(lanes["fields-scalar"].Single().EndsWith("[ui]", StringComparison.Ordinal), "Scalar fields were not dropped: " + lanes["fields-scalar"].Single());
            Require(lanes["stream-only"].Single().EndsWith("{ Stream = stdout }", StringComparison.Ordinal), "A stream without text was not the fallback: " + lanes["stream-only"].Single());
            Require(lanes["null-text"].Single().EndsWith("[]", StringComparison.Ordinal), "A null stream and text were not empty: " + lanes["null-text"].Single());
            return Task.CompletedTask;
        });

        await run("a surface that fails to dispose is reported, never thrown", () =>
        {
            var failures = new List<string>();
            var renderer = new QuietUiRenderer(1, new RecordingSurface { ThrowOnDispose = true }, (code, phase, message) => failures.Add(code + ":" + phase + ":" + message));
            renderer.Dispose();
            Require(failures.SequenceEqual(["UiRenderFailed:Ui:SyntheticDisposeFailure"]), "A dispose failure was not reported: " + string.Join(",", failures));
            return Task.CompletedTask;
        });

        await run("a Watch renderer starts on its heading, forgets every lane between cycles and stops drawing after a failure", () =>
        {
            var first = new RecordingSurface();
            new QuietUiRenderer(1, first, (_, _, _) => { }, ["Watch first"]).Dispose();
            Require(first.DrawCalls.Count != 0 && first.DrawCalls.All(call => call.Header.SequenceEqual(["Watch first"]) && call.Lanes.Length == 0),
                "The first Watch frame did not show the heading alone");

            var cycles = new RecordingSurface();
            using (var watch = new QuietUiRenderer(2, cycles, (_, _, _) => { }, ["Watch"]))
            {
                watch.Write("one", "k"); watch.NewLine("k");
                watch.PublishWatchFrame("p1", () => throw new InvalidOperationException("Unexpected fallback"));
                watch.Write("two", "k");
                watch.PublishWatchFrame("p2", () => ["fallback"]);
            }
            var last = Last(cycles.DrawCalls);
            Require(last.Header.SequenceEqual(["Watch", "p2"]) && last.Lanes.Single().Key == "k" && last.Lanes.Single().Lines.Single().EndsWith(" two", StringComparison.Ordinal),
                "A lane key reused by the next cycle kept its old history: " + string.Join("|", last.Header) + " / " + string.Join("|", last.Lanes.SelectMany(lane => lane.Lines)));

            var failures = new List<string>();
            var failing = new RecordingSurface { ThrowOnDraw = true };
            var renderer = new QuietUiRenderer(1, failing, (code, phase, message) => { lock (failures) failures.Add(code + ":" + phase + ":" + message); });
            var deadline = DateTimeOffset.UtcNow.AddSeconds(2);
            while (Volatile.Read(ref failing.Attempts) == 0 && DateTimeOffset.UtcNow < deadline) Thread.Sleep(10);
            Thread.Sleep(350);
            renderer.Dispose();
            Require(failing.Attempts == 1 && failures.SequenceEqual(["UiRenderFailed:Ui:SyntheticDrawFailure"]),
                "A failed surface was drawn again: attempts=" + failing.Attempts + " failures=" + string.Join(",", failures));
            return Task.CompletedTask;
        });

        await run("the renderer adds up its drawing time, advances the spinner once per interval and names only a foreign machine", () =>
        {
            var slow = new RecordingSurface { DelayMs = 30 };
            var timed = new QuietUiRenderer(1, slow, (_, _, _) => { });
            timed.Dispose();
            Require(timed.RenderMs >= 25, "The drawing time was not added up: " + timed.RenderMs);

            long interval = (long)Spectre.Console.Spinner.Known.Dots.Interval.TotalMilliseconds;
            int frames = Spectre.Console.Spinner.Known.Dots.Frames.Count;
            Require(QuietUiRenderer.FrameAt(0) == 0 && QuietUiRenderer.FrameAt(interval - 1) == 0 && QuietUiRenderer.FrameAt(interval) == 1
                && QuietUiRenderer.FrameAt(interval * frames - 1) == frames - 1 && QuietUiRenderer.FrameAt(interval * frames) == 0,
                "The spinner frame did not follow the interval: " + QuietUiRenderer.FrameAt(interval));

            var (surface, renderer) = NewRenderer(1);
            renderer.Write(new { Machine = "", Stream = "out", Text = "t" }, "k");
            renderer.Write(new { Machine = "box", Stream = "out", Text = "t" }, "box");
            renderer.Write(new { Machine = "other", Stream = "out", Text = "t" }, "j");
            renderer.Dispose();
            var lanes = Last(surface.DrawCalls).Lanes.ToDictionary(lane => lane.Key, lane => lane.Lines.Single());
            Require(lanes["k"].EndsWith("[out] t", StringComparison.Ordinal) && lanes["box"].EndsWith("[out] t", StringComparison.Ordinal) && lanes["j"].EndsWith("[out][other] t", StringComparison.Ordinal),
                "The machine prefix was wrong: " + string.Join("|", lanes.Values));
            return Task.CompletedTask;
        });

        await run("the dashboard of a redacted call draws nothing before its values are known, then masks its heading, its lanes and their keys with every value registered so far", () =>
        {
            var registry = new Quietly.RedactionRegistry();
            var surface = new RecordingSurface();
            var renderer = new QuietUiRenderer(2, surface, (_, _, _) => { }, null, true);
            renderer.SetHeader(["Project: s3cret", "", "C:/work/s3cret"]);
            renderer.Write("first s3cret", "box-s3cret");
            renderer.NewLine("box-s3cret");
            renderer.Write("second zq7kd", "box-s3cret");
            // Several ticks pass: the call has not read its command line yet, and no frame may show what it will hide.
            Thread.Sleep(350);
            Require(surface.DrawCalls.Count == 0, "A redacted dashboard drew before its values were known: " + surface.DrawCalls.Count);
            registry.Add("s3cret", "token");
            renderer.Redact(registry.Display);
            Require(WaitForDrawCountAbove(surface, 0) > 0, "A redacted dashboard never drew once its values were known");
            // A value registered later is masked from the next frame on, in the line committed before it too.
            registry.Add("zq7kd", "user");
            renderer.Dispose();
            var frame = Last(surface.DrawCalls);
            Require(frame.Header.SequenceEqual(["Project: [REDACTED:token]", "", "C:/work/[REDACTED:token]"]), "The heading of a redacted dashboard: " + string.Join("|", frame.Header));
            LaneSnapshot lane = frame.Lanes.Single();
            Require(lane.Key == "box-[REDACTED:token]" && lane.Lines.Count == 2 && lane.Lines[0].EndsWith(" first [REDACTED:token]", StringComparison.Ordinal)
                && lane.Lines[1].EndsWith(" second [REDACTED:user]", StringComparison.Ordinal), "The lane of a redacted dashboard: " + lane.Key + " / " + string.Join("|", lane.Lines));
            Require(!surface.DrawCalls.Any(call => call.Header.Concat(call.Lanes.SelectMany(shown => shown.Lines.Append(shown.Key))).Any(line => line.Contains("s3cret", StringComparison.Ordinal))),
                "A frame of a redacted dashboard showed a value registered before it drew");
            // A drawn line is no output of the tool: the report of the call counts none of these.
            Require(registry.Replacements == 0 && registry.Labels.All(label => label.Value == 0), "Drawing counted replacements: " + registry.Replacements);

            // A call whose redaction callback failed on the command line never gives the masks: its dashboard shows nothing, the last frame included.
            var silent = new RecordingSurface();
            var failedCall = new QuietUiRenderer(1, silent, (_, _, _) => { }, null, true);
            failedCall.SetHeader(["C:/work/s3cret"]);
            failedCall.Dispose();
            Require(silent.DrawCalls.Count == 0 && silent.DisposeCount == 1, "A dashboard without masks drew " + silent.DrawCalls.Count + " frames");

            // Outside a redaction the same lines are drawn as written.
            var (plainSurface, plain) = NewRenderer(1);
            plain.SetHeader(["Project: s3cret"]);
            plain.Write("line s3cret", "box-s3cret");
            plain.Dispose();
            var shownPlain = Last(plainSurface.DrawCalls);
            Require(shownPlain.Header.SequenceEqual(["Project: s3cret"]) && shownPlain.Lanes.Single().Key == "box-s3cret" && shownPlain.Lanes.Single().Lines.Single().EndsWith(" line s3cret", StringComparison.Ordinal),
                "A dashboard outside a redaction changed its lines");
            return Task.CompletedTask;
        });

        await run("a redacted Watch dashboard masks its command line with the running cycle and keeps each completed frame as its own cycle masked it", () =>
        {
            var surface = new RecordingSurface();
            var first = new Quietly.RedactionRegistry();
            first.Add("s3cret", "token");
            first.Add("zq7kd", "user");
            using (var watch = new QuietUiRenderer(1, surface, (_, _, _) => { }, ["Watch tool s3cret"], true))
            {
                Thread.Sleep(250);
                Require(surface.DrawCalls.Count == 0, "A redacted Watch drew its command line before the first cycle read it");
                watch.Redact(first.Display);
                watch.SetHeader(["dir zq7kd"]);
                watch.Write("line zq7kd", "k-zq7kd");
                watch.PublishWatchFrame("p1 s3cret", () => throw new InvalidOperationException("Unexpected fallback"));
                // The next cycle starts a redaction of its own, which knows the token and not yet the user.
                var second = new Quietly.RedactionRegistry();
                second.Add("s3cret", "token");
                watch.Redact(second.Display);
                int drawn = surface.DrawCalls.Count;
                Require(WaitForDrawCountAbove(surface, drawn + 1) > drawn + 1, "The Watch dashboard stopped drawing between two cycles");
                var kept = Last(surface.DrawCalls);
                Require(kept.Header.SequenceEqual(["Watch tool [REDACTED:token]", "p1 [REDACTED:token]", "dir [REDACTED:user]"]), "The frame a cycle completed: " + string.Join("|", kept.Header));
                Require(kept.Lanes.Single().Key == "k-[REDACTED:user]" && kept.Lanes.Single().Lines.Single().EndsWith(" line [REDACTED:user]", StringComparison.Ordinal),
                    "The lanes a cycle completed: " + kept.Lanes.Single().Key + " / " + string.Join("|", kept.Lanes.Single().Lines));
                // A cycle without a lane shows its preview, masked like the rest of its frame.
                watch.PublishWatchFrame("p2", () => ["preview s3cret zq7kd"]);
            }
            var last = Last(surface.DrawCalls);
            Require(last.Header.SequenceEqual(["Watch tool [REDACTED:token]", "p2", "preview [REDACTED:token] zq7kd"]) && last.Lanes.Length == 0, "The preview of a redacted Watch cycle: " + string.Join("|", last.Header));
            Require(!surface.DrawCalls.Any(call => call.Header.Any(line => line.Contains("s3cret", StringComparison.Ordinal))), "A frame of a redacted Watch showed its command line");
            return Task.CompletedTask;
        });

        await run("property: for randomly interleaved writes across randomly named lanes, every lane's final line reflects only its own latest write, independent of write order on other lanes", () =>
        {
            var random = new Random(Seed);
            for (int round = 0; round < 50; round++)
            {
                int laneCount = random.Next(1, 6);
                string[] keys = Enumerable.Range(0, laneCount).Select(i => "lane-" + i).ToArray();
                var expected = new Dictionary<string, string>();
                var (surface, renderer) = NewRenderer(1);
                int writeCount = random.Next(laneCount, laneCount * 5);
                var firstSeen = new List<string>();
                for (int i = 0; i < writeCount; i++)
                {
                    string key = keys[random.Next(0, laneCount)];
                    if (!firstSeen.Contains(key)) firstSeen.Add(key);
                    string marker = "r" + round + "-w" + i;
                    renderer.Write(Marker(marker), key);
                    expected[key] = marker;
                }
                renderer.Dispose();
                var lanes = Last(surface.DrawCalls).Lanes.ToArray();
                Require(lanes.Select(l => l.Key).SequenceEqual(firstSeen), $"Round {round}: lane order did not follow first-write arrival order");
                foreach (var lane in lanes)
                    Require(MarkerSuffix(lane.Lines.Single()) == "m" + expected[lane.Key], $"Round {round}: lane {lane.Key} did not reflect its own latest write");
            }
            return Task.CompletedTask;
        });
    }

    /// <summary>Constructs an isolated renderer/surface pair for one case.</summary>
    private static (RecordingSurface Surface, QuietUiRenderer Renderer) NewRenderer(int maxLines)
    {
        var surface = new RecordingSurface();
        return (surface, new QuietUiRenderer(maxLines, surface, (_, _, _) => { }));
    }

    /// <summary>A minimal event with no recognized shape, so Format's final fallback branch renders it as
    /// `"[date] m&lt;value&gt;"` -- the marker text is always the formatted line's exact suffix (after the one
    /// space following the closing bracket), independent of the non-deterministic date/machine prefix.</summary>
    private static object Marker(object value) => "m" + value;

    /// <summary>The marker text carried by a line Write(Marker(value)) produced, i.e. everything after the last `"] "`.</summary>
    private static string MarkerSuffix(string line) => line[(line.LastIndexOf("] ", StringComparison.Ordinal) + 2)..];

    /// <summary>Returns the last recorded Draw call -- the one Dispose's own final, synchronous Tick deterministically
    /// produces after every prior Write/NewLine, regardless of whether the background timer (period 100ms, due
    /// time Zero) also happened to fire one or more earlier draws of a now-stale, still-valid-but-superseded state.</summary>
    private static (string Glyph, string[] Header, LaneSnapshot[] Lanes) Last(List<(string Glyph, string[] Header, LaneSnapshot[] Lanes)> calls)
    {
        Require(calls.Count >= 1, "Expected at least one Draw call, observed none");
        return calls[^1];
    }

    /// <summary>Polls the live background timer for a draw whose header exactly matches, bounded so a stalled
    /// timer fails fast instead of hanging. Checks every recorded draw, not just the latest, since an earlier
    /// (pre-SetHeader) draw may already have landed in the list without invalidating a later matching one.</summary>
    private static bool WaitForHeader(RecordingSurface surface, string[] header)
    {
        var deadline = DateTimeOffset.UtcNow.AddSeconds(2);
        while (!surface.DrawCalls.Any(c => c.Header.SequenceEqual(header)) && DateTimeOffset.UtcNow < deadline) Thread.Sleep(10);
        return surface.DrawCalls.Any(c => c.Header.SequenceEqual(header));
    }

    private static int WaitForDrawCountAbove(RecordingSurface surface, int previousCount)
    {
        var deadline = DateTimeOffset.UtcNow.AddSeconds(2);
        while (surface.DrawCalls.Count <= previousCount && DateTimeOffset.UtcNow < deadline) Thread.Sleep(10);
        return surface.DrawCalls.Count;
    }

    private sealed class ThrowingToString { public override string ToString() => throw new InvalidOperationException("SyntheticToStringFailure"); }

    /// <summary>Test double for <see cref="IUiSurface"/>: records every Draw call instead of rendering, and never touches a real console.</summary>
    private sealed class RecordingSurface : IUiSurface
    {
        private readonly object sync = new();
        private readonly List<(string Glyph, string[] Header, LaneSnapshot[] Lanes)> calls = [];
        public List<(string Glyph, string[] Header, LaneSnapshot[] Lanes)> DrawCalls { get { lock (sync) return calls.ToList(); } }
        public int DisposeCount;
        public bool ThrowOnDraw;
        public bool ThrowOnDispose;
        /// <summary>Draw calls received, failed ones included.</summary>
        public int Attempts;
        /// <summary>Time each draw takes, in milliseconds.</summary>
        public int DelayMs;

        public void Draw(string spinnerGlyph, IReadOnlyList<string> header, IReadOnlyList<LaneSnapshot> lanes)
        {
            Interlocked.Increment(ref Attempts);
            if (DelayMs > 0) Thread.Sleep(DelayMs);
            if (ThrowOnDraw) throw new InvalidOperationException("SyntheticDrawFailure");
            lock (sync) calls.Add((spinnerGlyph, header.ToArray(), lanes.ToArray()));
        }

        public void Dispose()
        {
            DisposeCount++;
            if (ThrowOnDispose) throw new InvalidOperationException("SyntheticDisposeFailure");
        }
    }

    /// <summary>Console output that holds the first write of a live session, made before the session attaches, until
    /// the constructor under test has returned or one second has passed.</summary>
    /// <param name="returned">Set once the constructor has returned.</param>
    private sealed class HeldWriter(ManualResetEventSlim returned) : StringWriter
    {
        /// <summary>Whether the constructor returned while the session was held; null until the session writes.</summary>
        public bool? Early { get; private set; }

        public override void Write(string? value)
        {
            Early ??= returned.Wait(TimeSpan.FromSeconds(1));
            base.Write(value);
        }
    }

    /// <summary>A value whose text is null, so every <c>?? ""</c> fallback of the formatter is taken.</summary>
    private sealed class NullText { public override string? ToString() => null; }

    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
