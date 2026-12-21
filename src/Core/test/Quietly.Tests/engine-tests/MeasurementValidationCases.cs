using System.Text.Json;
using Quietly;

/// <summary>Every accepted value and every refusal of the strict telemetry boundary, record by record.</summary>
internal static class MeasurementValidationCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("measurement validation accepts every listed role, outcome, format and profile and refuses each bound", () =>
        {
            var basic = new MeasurementRecord("id");
            foreach (string? role in new[] { null, "Business", "Probe", "Observation", "Infrastructure" })
                Accept(basic with { Role = role }, "invocation");
            foreach (string? outcome in new[] { null, "Success", "Failed", "Timeout", "Cancelled", "Unsupported" })
                Accept(basic with { Outcome = outcome }, "invocation");
            foreach (string? format in new[] { null, "json", "yaml" })
                Accept(basic with { Format = format, DeliveryId = "d" }, "delivery");
            Accept(basic with
            {
                Sources = [new SourceMeasurement("s", "Business", 1, 2, 3, null, true)],
                Error = [new DiagnosticCode("Code_1-a.b", "Phase")],
                Execution = new ExecutionMeasurement("Finalized", new NativeMeasurement(Transport: "Pipe", Outcome: "Success", Error: "NativeFailed", ElapsedMs: 1),
                    2, 3, 1, [new ChildIssue("c", "Failed", "Unknown", [new DiagnosticCode("C", "P")]), new ChildIssue("e")], "Observed"),
                TokenMeasurements = [new TokenMeasurement("o200k_base", "1", 5), new TokenMeasurement("cl100k_base", "1", 6), new TokenMeasurement("o200k_base", "2", 7)],
                Allocation = new AllocationMeasurement(10, 1, 1, "Measured"),
                CompleteAllocation = new AllocationMeasurement(null, 1, 2, "ThreadChanged"),
            }, "invocation");
            Accept(basic with { Execution = new ExecutionMeasurement() }, "invocation");

            string Long(int length) => new('x', length);
            foreach (var (record, kind, code) in new (MeasurementRecord, string, string)[]
            {
                (basic, "other", "InvalidMeasurementKind"),
                (basic with { InvocationId = "" }, "invocation", "MeasurementTextLimit"),
                (basic with { RootId = Long(129) }, "invocation", "MeasurementTextLimit"),
                (basic, "delivery", "MeasurementTextLimit"),
                (basic with { Role = "Other" }, "invocation", "InvalidMeasurementRole"),
                (basic with { Outcome = "Other" }, "invocation", "InvalidMeasurementOutcome"),
                (basic with { Format = "xml" }, "invocation", "InvalidDeliveryFormat"),
                (basic with { Sources = Enumerable.Repeat(new SourceMeasurement("s", "Business"), 4097).ToArray() }, "invocation", "MeasurementCardinalityLimit"),
                (basic with { Error = Enumerable.Repeat(new DiagnosticCode("C"), 129).ToArray() }, "invocation", "MeasurementCardinalityLimit"),
                (basic with { Execution = new ExecutionMeasurement(Issues: Enumerable.Repeat(new ChildIssue("c"), 129).ToArray()) }, "invocation", "MeasurementCardinalityLimit"),
                (basic with { Sources = [new SourceMeasurement("s", "")] }, "invocation", "MeasurementTextLimit"),
                (basic with { Sources = [new SourceMeasurement("s", "Business", -1)] }, "invocation", "NegativeMeasurement"),
                (basic with { Error = [new DiagnosticCode("bad code")] }, "invocation", "InvalidDiagnosticCode"),
                (basic with { Error = [new DiagnosticCode("C", Long(65))] }, "invocation", "MeasurementTextLimit"),
                (basic with { Execution = new ExecutionMeasurement(Issues: [new ChildIssue("")]) }, "invocation", "MeasurementTextLimit"),
                (basic with { Execution = new ExecutionMeasurement(Issues: [new ChildIssue("c", Error: [new DiagnosticCode("C", "a b")])]) }, "invocation", "InvalidDiagnosticCode"),
                (basic with { OutputTokens = -1 }, "invocation", "NegativeMeasurement"),
                (basic with { TokenMeasurements = Enumerable.Range(0, 17).Select(i => new TokenMeasurement("o200k_base", i.ToString(System.Globalization.CultureInfo.InvariantCulture), 1)).ToArray() }, "invocation", "TokenMeasurementLimit"),
                (basic with { TokenMeasurements = [new TokenMeasurement("p50k_base", "1", 1)] }, "invocation", "InvalidTokenMeasurement"),
                (basic with { TokenMeasurements = [new TokenMeasurement("o200k_base", "1", 1), new TokenMeasurement("o200k_base", "1", 2)] }, "invocation", "InvalidTokenMeasurement"),
                (basic with { CallbackMs = double.NaN }, "invocation", "InvalidMeasurementDuration"),
                (basic with { SerializationMs = -1 }, "invocation", "InvalidMeasurementDuration"),
                (basic with { Execution = new ExecutionMeasurement(Native: new NativeMeasurement(Error: "bad code")) }, "invocation", "InvalidDiagnosticCode"),
                (basic with { Allocation = new AllocationMeasurement(1, 0, 1, "Measured") }, "invocation", "InvalidAllocationMeasurement"),
                (basic with { Allocation = new AllocationMeasurement(1, 1, 0, "Measured") }, "invocation", "InvalidAllocationMeasurement"),
                (basic with { Allocation = new AllocationMeasurement(1, 1, 1, "Other") }, "invocation", "InvalidAllocationMeasurement"),
                (basic with { Allocation = new AllocationMeasurement(1, 1, 2, "Measured") }, "invocation", "InvalidAllocationMeasurement"),
                (basic with { Allocation = new AllocationMeasurement(null, 1, 1, "Measured") }, "invocation", "InvalidAllocationMeasurement"),
                (basic with { Allocation = new AllocationMeasurement(null, 1, 1, "ThreadChanged") }, "invocation", "InvalidAllocationMeasurement"),
                (basic with { CompleteAllocation = new AllocationMeasurement(1, 1, 2, "ThreadChanged") }, "invocation", "InvalidAllocationMeasurement"),
            })
                Refuse(() => MeasurementModels.Validate(record, kind), code);

            Refuse(() => MeasurementModels.Validate(JsonDocument.Parse("{}").RootElement, "other"), "InvalidMeasurementKind");
            Refuse(() => MeasurementModels.Validate(JsonDocument.Parse("null").RootElement, "invocation"), "MeasurementSchemaRejected");
            Refuse(() => MeasurementModels.Validate(JsonDocument.Parse("{\"InvocationId\":\"i\",\"Message\":\"secret\"}").RootElement, "invocation"), "MeasurementSchemaRejected");
            Require(MeasurementModels.Validate(JsonDocument.Parse("{\"InvocationId\":\"i\",\"Outcome\":\"Success\"}").RootElement, "invocation").GetProperty("Outcome").GetString() == "Success", "A valid JSON record was changed");
            return Task.CompletedTask;
        });
    }

    /// <summary>Requires that a record is accepted and serialized with its identity.</summary>
    private static void Accept(MeasurementRecord record, string kind) =>
        Require(MeasurementModels.Validate(record, kind).GetProperty("InvocationId").GetString() == record.InvocationId, "A valid record was refused or changed: " + record);

    /// <summary>Requires that an action fails with the given telemetry code.</summary>
    private static void Refuse(Action action, string code)
    {
        string observed = "";
        try { action(); } catch (InvalidDataException error) { observed = error.Message; }
        Require(observed == code, "Expected " + code + ", observed '" + observed + "'");
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
