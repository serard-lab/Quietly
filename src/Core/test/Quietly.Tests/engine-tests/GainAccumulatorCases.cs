using System.Text.Json;
using Quietly;

/// <summary>Gain aggregation over hand-written records, compared with literal expectations.</summary>
internal static class GainAccumulatorCases
{
    /// <summary>Registers the cases; none touches a database.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("gain groups use each dimension, its fallback key, roots and failures", () =>
        {
            MeasurementRecord[] rows =
            [
                new("a"),
                new("b", ParentId: "a", Context: "c", Command: "cmd", SessionId: "s", HandlerId: "", Role: "Probe", Outcome: "Success"),
                new("c", HandlerId: "m", Outcome: "SUCCESS"),
            ];
            (string GroupBy, string Expected)[] table =
            [
                ("context", "(generic):2/2/1;c:1/0/0"), ("Command", ":2/2/1;cmd:1/0/0"), ("SESSION", ":2/2/1;s:1/0/0"),
                ("module", "(direct):2/1/1;m:1/1/0"), ("Role", ":2/2/1;Probe:1/0/0"), ("outcome", ":1/1/1;Success:1/0/0;SUCCESS:1/1/0"),
            ];
            foreach (var (groupBy, expected) in table)
            {
                var accumulator = new GainAccumulator(groupBy);
                foreach (var row in rows) accumulator.Add(row);
                string actual = string.Join(";", accumulator.Build(true).Groups.Select(group => $"{group.Key}:{group.Invocations}/{group.Roots}/{group.Failures}"));
                Require(actual == expected, $"Groups by {groupBy}: {actual}");
            }
            foreach (string bad in new[] { "", "x", "Contexts" })
            {
                try { _ = new GainAccumulator(bad); throw new InvalidOperationException("A grouping was accepted: " + bad); }
                catch (InvalidDataException error) when (error.Message == "InvalidGainGrouping") { }
            }
            return Task.CompletedTask;
        });

        await run("gain deliveries count root business deliveries, their token profiles and the reduction only when everything is known", () =>
        {
            var business = new SourceMeasurement("r1", "Business", StdoutBytesRead: 10, StderrBytesRead: 5, Complete: true);
            var observation = new SourceMeasurement("o1", "Observation", StdoutBytesRead: 1, Complete: false);
            var complete = new CompletenessMeasurement(true, true);
            var first = new MeasurementRecord("r1", DeliveryId: "d1", OutputBytes: 4, OutputTokens: 3, TokenProfile: "cl100k_base", TokenVersion: "v2",
                Completeness: complete, Sources: [business], TokenMeasurements: [new("o200k_base", "v1", 2)]);
            var second = new MeasurementRecord("r2", DeliveryId: "d2", OutputBytes: 6, OutputTokens: 9, TokenProfile: "cl100k_base", TokenVersion: "",
                Completeness: complete, Sources: [observation], TokenMeasurements: [new("o200k_base", "v1", 100)]);
            TokenMeasurement[] stored = [new("cl100k_base", "v1", 7)];
            MeasurementRecord[] ignored =
            [
                new("n1", ParentId: "r1", DeliveryId: "d3", OutputBytes: 50), new("p1", Role: "Probe", DeliveryId: "d4", OutputBytes: 50),
            ];

            JsonElement Summary(bool done, params MeasurementRecord[] extra)
            {
                var accumulator = new GainAccumulator("Context");
                accumulator.Add(new MeasurementRecord("r1", Sources: [business]));
                accumulator.Add(new MeasurementRecord("q1", Role: "Probe", Sources: [observation]));
                accumulator.Add(first);
                accumulator.Add(second, stored);
                foreach (var row in ignored.Concat(extra)) accumulator.Add(row);
                return JsonSerializer.SerializeToElement(accumulator.Build(done).Summary);
            }
            string Fields(JsonElement summary, params string[] names) => string.Join(",", names.Select(name => name + "=" + summary.GetProperty(name).GetRawText()));

            var known = Summary(true);
            Require(Fields(known, "Invocations", "Roots", "UniqueNativeSources", "BusinessBytesObserved", "AuxiliaryBytesObserved", "IncompleteSources",
                "RootDeliveries", "SerializedRoots", "UnserializedRoots", "SerializedBusinessBytesObserved", "RootDeliveryBytes", "ReductionBytes")
                == "Invocations=2,Roots=2,UniqueNativeSources=2,BusinessBytesObserved=15,AuxiliaryBytesObserved=1,IncompleteSources=1,"
                + "RootDeliveries=2,SerializedRoots=2,UnserializedRoots=0,SerializedBusinessBytesObserved=15,RootDeliveryBytes=10,ReductionBytes=5",
                "Known summary: " + known.GetRawText());
            Require(known.GetProperty("DeliveredTokensByProfile").GetRawText() ==
                """[{"TokenProfile":"cl100k_base","TokenVersion":"v1","OutputTokens":7,"MeasuredDeliveries":1,"UnmeasuredDeliveries":1,"CoverageComplete":false},"""
                + """{"TokenProfile":"cl100k_base","TokenVersion":"v2","OutputTokens":3,"MeasuredDeliveries":1,"UnmeasuredDeliveries":1,"CoverageComplete":false},"""
                + """{"TokenProfile":"o200k_base","TokenVersion":"v1","OutputTokens":2,"MeasuredDeliveries":1,"UnmeasuredDeliveries":1,"CoverageComplete":false}]""",
                "Token totals: " + known.GetProperty("DeliveredTokensByProfile").GetRawText());

            Require(Fields(Summary(false), "RootDeliveryBytes", "ReductionBytes") == "RootDeliveryBytes=10,ReductionBytes=null", "A partial scan claimed a reduction");
            var unsized = new MeasurementRecord("r5", DeliveryId: "d5", OutputTokens: 5, TokenProfile: "gpt2", TokenVersion: "v", Completeness: complete, Sources: []);
            Require(Fields(Summary(true, unsized), "RootDeliveries", "RootDeliveryBytes", "ReductionBytes") == "RootDeliveries=3,RootDeliveryBytes=null,ReductionBytes=null", "An unsized delivery kept the totals");
            var partial = new MeasurementRecord("r6", DeliveryId: "d6", OutputBytes: 1, Completeness: new(true, false), Sources: []);
            Require(Fields(Summary(true, partial), "RootDeliveryBytes", "ReductionBytes") == "RootDeliveryBytes=11,ReductionBytes=null", "An incomplete analysis kept the reduction");
            var unsourced = new MeasurementRecord("r7", DeliveryId: "d7", OutputBytes: 1, Completeness: complete);
            Require(Fields(Summary(true, unsourced), "ReductionBytes") == "ReductionBytes=null", "A delivery without sources kept the reduction");
            var open = new MeasurementRecord("r8", DeliveryId: "d8", OutputBytes: 1, Completeness: complete, Sources: [new("s8", "business", StdoutBytesRead: 3, StderrBytesRead: 0, Complete: false)]);
            Require(Fields(Summary(true, open), "ReductionBytes") == "ReductionBytes=null", "An incomplete business source kept the reduction");
            var unmeasured = new MeasurementRecord("r9", DeliveryId: "d9", OutputBytes: 1, Completeness: complete, Sources: [new("s9", "Business", StdoutBytesRead: 3, Complete: true)]);
            Require(Fields(Summary(true, unmeasured), "ReductionBytes") == "ReductionBytes=null", "A business source of unknown size kept the reduction");
            var terminal = new MeasurementRecord("r10", DeliveryId: "d10", OutputBytes: 1, Completeness: complete, Sources: [new("s10", "Business", TerminalBytesRead: 8, Complete: true)]);
            Require(Fields(Summary(true, terminal), "SerializedBusinessBytesObserved", "ReductionBytes") == "SerializedBusinessBytesObserved=23,ReductionBytes=12", "A terminal source was not compared");
            return Task.CompletedTask;
        });
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
