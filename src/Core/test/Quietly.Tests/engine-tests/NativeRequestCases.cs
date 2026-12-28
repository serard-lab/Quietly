using System.Collections;
using System.Text.Json;
using Quietly;

/// <summary>Start and metadata requests of both transports, checked field by field before any process exists.</summary>
internal static class NativeRequestCases
{
    /// <summary>Registers the cases; none starts a process.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("isolated start requests apply defaults and refuse each field outside its limit", () =>
        {
            var parsed = InvocationRequest.Parse(Json(new Dictionary<string, object?>()));
            Require(Render(parsed) == "i|f|a,b|d|A=1,B=|Pipe|80x24|5|30|16384|0|False||False", "Defaults: " + Render(parsed));
            var explicitValues = InvocationRequest.Parse(Json(new() { ["DrainTimeoutSeconds"] = 0.05, ["ReadBlockBytes"] = 1024, ["InputPath"] = "in", ["PrepareMeasurements"] = true, ["Transport"] = "Pty", ["KeepInputOpen"] = true, ["Columns"] = 1000, ["Rows"] = 1 }));
            Require(Render(explicitValues) == "i|f|a,b|d|A=1,B=|Pty|1000x1|5|0.05|1024|0|True|in|True", "Explicit: " + Render(explicitValues));
            Require(InvocationRequest.Parse(Json(new() { ["InputPath"] = null, ["InvocationId"] = new string('x', 128) })).InputPath is null, "A null input path was kept");
            Require(InvocationRequest.Parse(Json(new() { ["InputPath"] = 5 })).InputPath is null, "A numeric input path was read");
            (string Field, object? Value, string Code)[] refused =
            [
                ("TimeoutSeconds", 0, "TimeoutSeconds"), ("DrainTimeoutSeconds", 0.04, "DrainTimeoutSeconds"), ("DrainTimeoutSeconds", 300.5, "DrainTimeoutSeconds"),
                ("ReadBlockBytes", 1023, "ReadBlockBytes"), ("ReadBlockBytes", 16385, "ReadBlockBytes"), ("Columns", 0, "TerminalSize"), ("Rows", 1001, "TerminalSize"),
                ("Transport", "Tcp", "InvalidTransport"), ("InvocationId", "", "InvalidInvocationId"), ("InvocationId", new string('x', 129), "InvalidInvocationId"),
            ];
            foreach (var (field, value, code) in refused)
                Require(Code(() => InvocationRequest.Parse(Json(new() { [field] = value }))) == code, $"{field}={value} gave {Code(() => InvocationRequest.Parse(Json(new() { [field] = value })))}");
            return Task.CompletedTask;
        });

        await run("in-process start requests pass the same limits and refuse missing native fields", () =>
        {
            var start = Metadata(Start(new()));
            Require(start.Action == "start" && Render(start.Start!) == "i|f|a,b|d|A=1,B=|Pipe|80x24|5|30|16384|0|False||False", "Start: " + Render(start.Start!));
            (string Field, object? Value, string Code)[] refused =
            [
                ("TimeoutSeconds", 0.0, "TimeoutSeconds"), ("DrainTimeoutSeconds", 0.0, "DrainTimeoutSeconds"), ("ReadBlockBytes", 1, "ReadBlockBytes"),
                ("Columns", 0, "TerminalSize"), ("Transport", "Tcp", "InvalidTransport"), ("InvocationId", "", "InvalidInvocationId"),
                ("FilePath", "", "InvalidNativeRequest"), ("WorkingDirectory", "", "InvalidNativeRequest"),
            ];
            foreach (var (field, value, code) in refused)
                Require(Code(() => Metadata(Start(new() { [field] = value }))) == code, $"{field}={value} gave {Code(() => Metadata(Start(new() { [field] = value })))}");
            foreach (string missing in new[] { "ArgumentList", "Environment", "SuccessExitCodes" })
            {
                var header = Start(new());
                header.Remove(missing);
                Require(Code(() => Metadata(header)) == "InvalidNativeRequest", "Missing " + missing + " gave " + Code(() => Metadata(header)));
            }
            return Task.CompletedTask;
        });

        await run("metadata requests read each action's closed fields and refuse anything else", () =>
        {
            Require(Code(() => Metadata(Enumerable.Range(0, 32).ToDictionary(index => (object)("k" + index), index => (object?)index).Append(new("Action", "hello")).ToHashtable())) == "ControlFrameTooLarge", "33 fields were read");
            Require(Code(() => Metadata(Enumerable.Range(0, 31).ToDictionary(index => (object)("k" + index), index => (object?)index).Append(new("Action", "hello")).ToHashtable())) == "MeasurementSchemaRejected", "32 fields were refused by count");
            Require(Code(() => Metadata(new Hashtable { ["Action"] = "allocations", ["Precise"] = true, ["Extra"] = 1 })) == "MeasurementSchemaRejected", "An allocation request read an unknown field");
            Require(Code(() => Metadata(new Hashtable { ["Action"] = "save", ["Kind"] = "invocation", ["Metadata"] = new Hashtable { ["InvocationId"] = "m" }, ["Extra"] = 1 })) == "MeasurementSchemaRejected", "A save read an unknown field");
            Require(Code(() => Metadata(new Hashtable { ["Action"] = "scrub", ["Confirmed"] = true, ["Extra"] = 1 })) == "MeasurementSchemaRejected", "A scrub read an unknown field");
            Require(Metadata(new Hashtable { ["Action"] = "hello", ["Version"] = 1, ["RequestId"] = "r" }).Action == "hello", "Version or RequestId was refused");
            Require(Code(() => Metadata(new Hashtable { ["Action"] = "shutdown", ["Data"] = 1 })) == "MeasurementSchemaRejected", "An unknown field was read");
            Require(Metadata(new Hashtable { ["Action"] = "allocations", ["Precise"] = true }).Precise, "Precise was lost");
            Require(!Metadata(new Hashtable { ["Action"] = "allocations", ["Precise"] = false }).Precise, "Precise was invented");
            foreach (object? bad in new object?[] { null, "true", 1 })
                Require(Code(() => Metadata(new Hashtable { ["Action"] = "allocations", ["Precise"] = bad })) == "InvalidAllocationPrecision", "Precise accepted " + bad);
            Require(Code(() => Metadata(new Hashtable { ["Action"] = "allocations" })) == "InvalidAllocationPrecision", "A missing precision was accepted");

            var save = Metadata(new Hashtable { ["Action"] = "save", ["Kind"] = "delivery", ["Metadata"] = new Hashtable { ["InvocationId"] = "m", ["OutputBytes"] = 3 } });
            Require(save.Kind == "delivery" && save.Measurement is { InvocationId: "m", OutputBytes: 3 } && !save.MeasurePhases, "Save: " + save.Measurement);
            Require(Metadata(new Hashtable { ["Action"] = "save", ["Kind"] = "invocation", ["MeasurePhases"] = true, ["Metadata"] = new Hashtable { ["InvocationId"] = "m" } }).MeasurePhases, "MeasurePhases was lost");
            Require(Code(() => Metadata(new Hashtable { ["Action"] = "save", ["Kind"] = "invocation", ["MeasurePhases"] = "yes", ["Metadata"] = new Hashtable { ["InvocationId"] = "m" } })) == "InvalidPhaseMeasurement", "A text phase flag was read");

            var gain = Metadata(new Hashtable { ["Action"] = "gain", ["From"] = 1L, ["To"] = 2L, ["GroupBy"] = "Role" });
            Require(gain.Selection == new GainSelection(1, 2, GroupBy: "Role"), "Gain: " + gain.Selection);
            foreach (string action in new[] { "gain-poll", "gain-release" })
            {
                var report = Metadata(new Hashtable { ["Action"] = action, ["ReportId"] = new string('r', 128) });
                Require(report.ReportId == new string('r', 128) && report.After == 0, action + " lost its report");
                Require(Code(() => Metadata(new Hashtable { ["Action"] = action, ["ReportId"] = "r", ["After"] = 1 })) == "MeasurementSchemaRejected", action + " read After");
            }
            Require(Metadata(new Hashtable { ["Action"] = "gain-next", ["ReportId"] = "r", ["After"] = "5" }).After == 5, "After was lost");
            Require(Metadata(new Hashtable { ["Action"] = "gain-next", ["ReportId"] = "r" }).After == 0, "After was invented");
            foreach (string bad in new[] { "", new string('r', 129) })
                Require(Code(() => Metadata(new Hashtable { ["Action"] = "gain-poll", ["ReportId"] = bad })) == "InvalidReportIdentity", "Report identity accepted: " + bad.Length);
            Require(Metadata(new Hashtable { ["Action"] = "scrub", ["Confirmed"] = true }).Confirmed, "Confirmed was lost");
            Require(!Metadata(new Hashtable { ["Action"] = "scrub", ["Confirmed"] = "true" }).Confirmed && !Metadata(new Hashtable { ["Action"] = "scrub" }).Confirmed, "A confirmation was invented");
            // An unknown action carries no field; the session refuses it by name.
            Require(Metadata(new Hashtable { ["Action"] = "drop" }).Action == "drop" && Code(() => Metadata(new Hashtable { ["Action"] = "drop", ["Extra"] = 1 })) == "MeasurementSchemaRejected",
                "An unknown action carried a field");
            return Task.CompletedTask;
        });

        await run("closed records read only declared fields of the declared type, up to their cardinality", () =>
        {
            static string Read<T>(object? value) => Code(() => ClosedRecord.Read<T>(value!, Adapt));
            static Hashtable Record(params (string Key, object? Value)[] fields) { var map = new Hashtable { ["InvocationId"] = "i" }; foreach (var (key, value) in fields) map[key] = value; return map; }
            var allocation = new AllocationMeasurement(5, 1, 1, "Measured");
            Require(ReferenceEquals(ClosedRecord.Read<MeasurementRecord>(Record(("Allocation", allocation)), Adapt).Allocation, allocation), "A measured allocation was copied");
            var defaults = ClosedRecord.Read<SourceMeasurement>(new Hashtable { ["InvocationId"] = "s", ["Role"] = "Business" }, Adapt);
            Require(defaults is { Complete: false, StdoutBytesRead: null }, "Missing fields did not take their defaults");
            Require(ClosedRecord.Read<MeasurementRecord>(new Bag(), Adapt).InvocationId == "bag", "A property bag was not adapted");
            Require(ClosedRecord.Read<MeasurementRecord>(Record(("OutputBytes", 7u), ("CallbackMs", 2), ("Truncated", null)), Adapt) is { OutputBytes: 7, CallbackMs: 2.0, Truncated: null }, "Numeric widening changed");
            foreach (object[] integers in new[] { new object[] { (byte)1, (sbyte)2, (short)3 }, new object[] { (ushort)1, 2u, 3UL }, new object[] { 1L, (short)2, 3 } })
            {
                var selection = ClosedRecord.Read<GainSelection>(new Hashtable { ["From"] = integers[0], ["To"] = integers[1], ["MaxEvents"] = integers[2] }, Adapt);
                Require(selection is { From: 1, To: 2, MaxEvents: 3 }, "An integer kind was not widened: " + integers[0].GetType().Name);
            }
            Require(ClosedRecord.Read<GainSelection>(new Hashtable { ["To"] = 5L }, Adapt) is { From: 0, To: 5, Context: null, GroupBy: "Context" }, "A missing number without a default was not zero");
            using (var literal = JsonDocument.Parse("null"))
                Require(Code(() => GainSelection.Parse(literal.RootElement)) == "InvalidGainSelection", "A null selection was read");
            (object? Value, string Label)[] refused =
            [
                (Record(("Data", 1)), "unknown field"), (new Hashtable { [1] = "i" }, "non-text key"), (Record(("Context", 3)), "number as text"),
                (Record(("Truncated", 1)), "number as flag"), (Record(("OutputBytes", true)), "flag as number"), (Record(("OutputBytes", 1.5)), "fraction as integer"),
                (Record(("CallbackMs", "1")), "text as number"), (Record(("Sources", "s")), "text as list"), (Record(("Sources", 3)), "number as list"),
                (new Hashtable { ["InvocationId"] = "s", ["Role"] = "Business", ["Complete"] = null }, "null flag"),
            ];
            foreach (var (value, label) in refused)
            {
                string code = value is Hashtable { Count: 3 } map && map.ContainsKey("Complete") ? Read<SourceMeasurement>(value) : Read<MeasurementRecord>(value);
                Require(code == "MeasurementSchemaRejected", label + " gave " + code);
            }
            object[] sources = Enumerable.Repeat<object>(new Hashtable { ["InvocationId"] = "s", ["Role"] = "Business" }, 4096).ToArray();
            Require(ClosedRecord.Read<MeasurementRecord>(Record(("Sources", sources)), Adapt).Sources!.Length == 4096, "4096 sources were refused");
            Require(Read<MeasurementRecord>(Record(("Sources", sources.Append(sources[0]).ToArray()))) == "MeasurementCardinalityLimit", "4097 sources were read");
            int textLimit = Protocol.HeaderLimit / 2;
            Require(ClosedRecord.Read<StartArguments>(new Hashtable { ["ArgumentList"] = Enumerable.Repeat<object>("a", textLimit).ToArray() }, Adapt).ArgumentList.Length == textLimit, "The longest argument list was refused");
            Require(Read<StartArguments>(new Hashtable { ["ArgumentList"] = Enumerable.Repeat<object>("a", textLimit + 1).ToArray() }) == "MeasurementCardinalityLimit", "An argument list over the limit was read");
            Require(Read<StartCodes>(new Hashtable { ["SuccessExitCodes"] = Enumerable.Repeat<object>(0, textLimit + 1).ToArray() }) == "MeasurementCardinalityLimit", "An exit code list over the limit was read");

            var environment = ClosedRecord.Read<StartEnvironment>(new Hashtable { ["Environment"] = new Hashtable { ["A"] = "1", ["B"] = null, ["C"] = new System.Management.Automation.PSObject("3") } }, Adapt).Environment;
            Require(environment.Count == 3 && (string)environment["A"]! == "1" && environment["B"] is null && (string)environment["C"]! == "3", "The environment changed");
            foreach (object bad in new object[] { "A=1", new Hashtable { [1] = "1" }, new Hashtable { ["A"] = 1 } })
                Require(Read<StartEnvironment>(new Hashtable { ["Environment"] = bad }) == "InvalidEnvironment", "Environment accepted " + bad);
            return Task.CompletedTask;
        });
    }

    /// <summary>One closed record holding a text list.</summary>
    /// <param name="ArgumentList">Argument vector.</param>
    internal sealed record StartArguments(string[] ArgumentList);
    /// <summary>One closed record holding an integer list.</summary>
    /// <param name="SuccessExitCodes">Exit codes.</param>
    internal sealed record StartCodes(int[] SuccessExitCodes);
    /// <summary>One closed record holding an environment.</summary>
    /// <param name="Environment">Overrides.</param>
    internal sealed record StartEnvironment(IDictionary Environment);

    /// <summary>A caller object that is not a dictionary, adapted by <see cref="Adapt"/>.</summary>
    private sealed class Bag;

    /// <summary>Adapts the test bag to a dictionary; any other value is refused.</summary>
    /// <param name="value">Caller value.</param>
    private static IDictionary Adapt(object value) => value is Bag ? new Hashtable { ["InvocationId"] = "bag" } : throw new InvalidOperationException("Unexpected adaptation");

    /// <summary>Builds an isolated start header with one field replaced, added or set to null.</summary>
    /// <param name="changes">Fields to set.</param>
    private static JsonElement Json(Dictionary<string, object?> changes)
    {
        var header = new Dictionary<string, object?>
        {
            ["InvocationId"] = "i", ["FilePath"] = "f", ["ArgumentList"] = new[] { "a", "b" }, ["WorkingDirectory"] = "d",
            ["Environment"] = new Dictionary<string, string?> { ["A"] = "1", ["B"] = null }, ["Transport"] = "Pipe", ["Columns"] = 80, ["Rows"] = 24,
            ["TimeoutSeconds"] = 5.0, ["SuccessExitCodes"] = new[] { 0 }, ["KeepInputOpen"] = false,
        };
        foreach (var (key, value) in changes) header[key] = value;
        return JsonSerializer.SerializeToElement(header);
    }

    /// <summary>Builds an in-process start header with one field replaced.</summary>
    /// <param name="changes">Fields to set.</param>
    private static Hashtable Start(Dictionary<string, object?> changes)
    {
        var header = new Hashtable
        {
            ["Action"] = "start", ["InvocationId"] = "i", ["FilePath"] = "f", ["ArgumentList"] = new object[] { "a", "b" }, ["WorkingDirectory"] = "d",
            ["Environment"] = new System.Collections.Specialized.OrderedDictionary { ["A"] = "1", ["B"] = null }, ["Transport"] = "Pipe", ["Columns"] = 80, ["Rows"] = 24,
            ["TimeoutSeconds"] = 5.0, ["SuccessExitCodes"] = new object[] { 0 }, ["KeepInputOpen"] = false,
        };
        foreach (var (key, value) in changes) header[key] = value;
        return header;
    }

    /// <summary>Reads one metadata header with the test adapter.</summary>
    private static LocalMetadataRequest Metadata(Hashtable header) => new(header, Adapt);

    /// <summary>Renders a native request on one line, environment sorted.</summary>
    private static string Render(InvocationRequest request) => string.Join("|",
        request.Id, request.FilePath, string.Join(",", request.Arguments), request.Directory,
        string.Join(",", request.Environment.Cast<DictionaryEntry>().Select(entry => $"{entry.Key}={entry.Value}").Order(StringComparer.Ordinal)),
        request.Transport, $"{request.Columns}x{request.Rows}", request.TimeoutSeconds.ToString(System.Globalization.CultureInfo.InvariantCulture),
        request.DrainTimeoutSeconds.ToString(System.Globalization.CultureInfo.InvariantCulture), request.ReadBlockBytes, string.Join(",", request.SuccessCodes),
        request.KeepInputOpen, request.InputPath, request.PrepareMeasurements);

    /// <summary>Returns the stable code of a refusal: its message, or the parameter of a range error; "none" when accepted.</summary>
    private static string Code(Action action)
    {
        try { action(); return "none"; }
        catch (ArgumentOutOfRangeException error) { return error.ParamName ?? error.Message; }
        catch (ArgumentException error) { return error.Message; }
        catch (InvalidDataException error) { return error.Message; }
    }

    /// <summary>Returns the stable code of a refused read.</summary>
    private static string Code<T>(Func<T> read) => Code(() => { _ = read(); });

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    /// <summary>Copies pairs into a hashtable.</summary>
    private static Hashtable ToHashtable(this IEnumerable<KeyValuePair<object, object?>> pairs)
    {
        var table = new Hashtable();
        foreach (var (key, value) in pairs) table[key] = value;
        return table;
    }
}
