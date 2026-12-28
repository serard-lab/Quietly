using System.Collections;
using System.Management.Automation;
using Quietly;

/// <summary>Telemetry projection and reduction against literal expectations.</summary>
internal static class TelemetryProjectionCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("telemetry projection keeps the closed execution fields and strips every error message", () =>
        {
            var fields = new Hashtable
            {
                ["Other"] = "kept",
                ["Error"] = new object[] { new Hashtable { ["Code"] = "E", ["Phase"] = "Q", ["Message"] = "secret" } },
                ["Execution"] = new Hashtable
                {
                    ["State"] = "Finalized", ["ElapsedMs"] = 1.5, ["CallbackMs"] = 2.0, ["Children"] = 1, ["EffectStatus"] = "Observed", ["Extra"] = "dropped",
                    ["Native"] = new Hashtable { ["ProcessId"] = 9, ["Outcome"] = "Success", ["Unlisted"] = "dropped" },
                    ["Issues"] = new object[] { Bag(("InvocationId", "c"), ("Outcome", "Failed"), ("EffectStatus", "Unknown"), ("Message", "dropped"),
                        ("Error", new object[] { Bag(("Code", "X"), ("Phase", "P"), ("Message", "secret")) })) },
                },
            };
            IDictionary projected = MeasurementTelemetry.Project(fields, MetadataAdapter.Instance);
            Require(Render(projected) == "CallbackMs=2;Error=[Code=E;Phase=Q];Execution=CallbackMs=2;Children=1;EffectStatus=Observed;ElapsedMs=1.5;Issues=[EffectStatus=Unknown;Error=[Code=X;Phase=P];InvocationId=c;Outcome=Failed];Native=Outcome=Success;ProcessId=9;State=Finalized;Other=kept",
                "Projection: " + Render(projected));
            string[] native = ["ProcessId", "Transport", "ReadBlockBytes", "ExitCode", "Outcome", "StdinBytesWritten", "StdoutBytesRead", "StderrBytesRead", "TerminalBytesRead", "ElapsedMs", "SourceComplete", "Error", "State", "EffectStatus"];
            var every = new Hashtable { ["Unlisted"] = "dropped" };
            foreach (string name in native) every[name] = name + "-value";
            var full = (IDictionary)((IDictionary)MeasurementTelemetry.Project(new Hashtable { ["Error"] = null, ["Execution"] = new Hashtable { ["State"] = "Finalized", ["Issues"] = Array.Empty<object>(), ["Native"] = every } }, MetadataAdapter.Instance)["Execution"]!)["Native"]!;
            Require(full.Count == native.Length && native.All(name => (string)full[name]! == name + "-value"), "Native fields were not all kept: " + Render(full));
            var fresh = new NativeExecutionSnapshot();
            Require(fresh.Transport == "" && fresh.Outcome == "" && fresh.State == "" && fresh.EffectStatus == "", "A new native snapshot has empty text fields");
            var bare = new Hashtable { ["Error"] = null, ["Execution"] = Bag(("State", "Finalized"), ("Issues", Array.Empty<object>())) };
            Require(Render(MeasurementTelemetry.Project(bare, MetadataAdapter.Instance)) == "CallbackMs=;Error=[];Execution=Issues=[];Native=;State=Finalized", "Bare: " + Render(MeasurementTelemetry.Project(bare, MetadataAdapter.Instance)));
            return Task.CompletedTask;
        });

        await run("telemetry reduction counts unique complete business sources and stays unknown otherwise", () =>
        {
            object complete = new Hashtable { ["Source"] = true, ["Analysis"] = true };
            Hashtable Source(string id, string role, bool done, long? stdout, long? stderr, long? terminal) => new()
            {
                ["InvocationId"] = id, ["Role"] = role, ["Complete"] = done, ["StdoutBytesRead"] = stdout, ["StderrBytesRead"] = stderr, ["TerminalBytesRead"] = terminal,
            };
            (string Label, object[] Sources, object Completeness, long Output, long? Expected)[] table =
            [
                ("pipes", [Source("a", "Business", true, 10, 5, null)], complete, 3, 12),
                ("duplicate", [Source("a", "Business", true, 1, 1, null), Source("A", "Business", true, 10, 5, null)], complete, 0, 15),
                ("terminal", [Source("t", "Business", true, null, null, 20)], complete, 25, -5),
                ("auxiliary", [Source("p", "Probe", false, null, null, null), Source("b", "business", true, 4, 4, null)], complete, 8, 0),
                ("incomplete", [Source("a", "Business", false, 10, 5, null)], complete, 3, null),
                ("unknown", [Source("a", "Business", true, 10, null, null)], complete, 3, null),
                ("source", [Source("a", "Business", true, 10, 5, null)], new Hashtable { ["Source"] = false, ["Analysis"] = true }, 3, null),
                ("analysis", [Source("a", "Business", true, 10, 5, null)], new Hashtable { ["Source"] = true, ["Analysis"] = false }, 3, null),
                ("none", [], complete, 7, -7),
            ];
            foreach (var (label, sources, completeness, output, expected) in table)
            {
                long? actual = MeasurementTelemetry.Reduction(sources, completeness, output, MetadataAdapter.Instance);
                Require(actual == expected, label + ": " + actual);
            }
            // Counters taken from caller metadata may be absurd; their sum is refused rather than wrapped.
            foreach (object[] huge in new[] { new object[] { Source("a", "Business", true, long.MaxValue, 1, null) }, new object[] { Source("a", "Business", true, null, null, long.MaxValue), Source("b", "Business", true, null, null, 1) } })
            {
                bool refused = false;
                try { MeasurementTelemetry.Reduction(huge, complete, 0, MetadataAdapter.Instance); }
                catch (OverflowException) { refused = true; }
                Require(refused, "An overflowing source total was accepted");
            }
            try { MeasurementTelemetry.Reduction(Array.Empty<object>(), complete, -1, MetadataAdapter.Instance); throw new Exception("A negative delivery size was accepted"); }
            catch (ArgumentOutOfRangeException error) when (error.ParamName == "outputBytes") { }
            return Task.CompletedTask;
        });
    }

    /// <summary>A PowerShell property bag, read through the adapter rather than as a dictionary.</summary>
    private static PSObject Bag(params (string Name, object? Value)[] fields)
    {
        var bag = new PSObject();
        foreach (var (name, value) in fields) bag.Properties.Add(new PSNoteProperty(name, value));
        return bag;
    }

    /// <summary>Renders maps with sorted keys and sequences in brackets.</summary>
    private static string Render(object? value) => value switch
    {
        IDictionary map => string.Join(";", map.Keys.Cast<object>().Select(key => key.ToString()!).Order(StringComparer.Ordinal).Select(key => key + "=" + Render(map[key]))),
        string text => text,
        IEnumerable items => "[" + string.Join(",", items.Cast<object?>().Select(Render)) + "]",
        null => "",
        _ => Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture)!,
    };

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
