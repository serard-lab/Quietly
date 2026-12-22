using System.Collections;
using System.Collections.Specialized;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text.Json;
using Quietly.Cmdlets;

/// <summary>Delivery edges: the JSON writer's scalar forms and the reduced document of an over-budget delivery.</summary>
internal static class DeliveryEdgeCases
{
    /// <summary>Offline failed result with a large business value and a caller-chosen error value.</summary>
    private const string FailedResult = "param($failure) [pscustomobject][ordered]@{SchemaVersion=1;Outcome='Failed';Data=('x' * 2000);InvocationId='t';Context='c';Error=$failure;"
        + "Completeness=[pscustomobject]@{Source=$true;Analysis=$true};Measurement=[pscustomobject]@{Status='CountersOnly';OutputBytes=$null;OutputTokens=$null;ReductionBytes=$null;StorageError=$null};"
        + "Deliveries=[Collections.Generic.List[object]]::new();Internal=@{Sources=[ordered]@{};Request=@{};Offline=$true}}";

    /// <summary>Runs the cases on the shared runspace.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace exposing the delivery cmdlets.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        await run("the delivery JSON writer renders every scalar form and stringifies values past its depth", () =>
        {
            var document = new OrderedDictionary
            {
                ["c"] = 'x', ["u"] = ulong.MaxValue, ["f"] = 1.5f, ["n"] = double.NaN, ["p"] = double.PositiveInfinity, ["m"] = 1.25m,
                ["t"] = new DateTime(2026, 1, 2, 3, 4, 5, DateTimeKind.Utc), ["o"] = new DateTimeOffset(2026, 1, 2, 3, 4, 5, TimeSpan.Zero),
                ["e"] = DayOfWeek.Monday, ["s"] = (short)3, ["w"] = PSObject.AsPSObject(5), ["d"] = new Hashtable(), ["a"] = new[] { 1 }, ["g"] = Guid.Empty,
            };
            const string Expected = "{\"c\":\"x\",\"u\":18446744073709551615,\"f\":1.5,\"n\":\"NaN\",\"p\":\"Infinity\",\"m\":1.25,\"t\":\"2026-01-02T03:04:05.0000000Z\","
                + "\"o\":\"2026-01-02T03:04:05.0000000+00:00\",\"e\":\"Monday\",\"s\":3,\"w\":5,\"d\":\"System.Collections.Hashtable\",\"a\":\"System.Int32[]\",\"g\":\"00000000-0000-0000-0000-000000000000\"}";
            string actual = JsonText.Compress(document, 1);
            Require(actual == Expected, "Scalars: " + actual);
            var custom = new PSObject();
            custom.Properties.Add(new PSNoteProperty("X", new object?[] { null, "y" }));
            Require(JsonText.Compress(custom, 2) == "{\"X\":[null,\"y\"]}" && JsonText.Compress(new { Y = 2 }, 1) == "{\"Y\":2}", "Objects were not written by property");
            return Task.CompletedTask;
        });

        await run("an over-budget delivery keeps a short error code, cuts a long one and drops it when the reduced document is still too large", () =>
        {
            (string Error, string Cmdlet, string? Code)[] table =
            [
                ("@(@{Code=('C' * 20);Message='m'})", "ConvertTo-QuietJson", new string('C', 20)),
                ("[pscustomobject]@{Code='single'}", "ConvertTo-QuietJson", "single"),
                ("@(@{Code=('L' * 80);Message='m'})", "ConvertTo-QuietJson", null),
                ("@()", "ConvertTo-QuietJson", null),
                ("'plain'", "ConvertTo-QuietJson", ""),
                ("@(@{Code=('L' * 80);Message='m'})", "ConvertTo-QuietYaml", null),
            ];
            foreach (var (error, cmdlet, code) in table)
            {
                object result = DeliveryCmdletCases.Script(runspace, "& {" + FailedResult + "} (" + error + ")").Single();
                string text = (string)DeliveryCmdletCases.Script(runspace, "param($r) " + cmdlet + " $r -MaxOutputBytes 256 -Tokenizer off", result).Single().BaseObject;
                Require(System.Text.Encoding.UTF8.GetByteCount(text) <= 256 && text.Contains("OutputBudget", StringComparison.Ordinal), cmdlet + " " + error + ": " + text);
                if (cmdlet == "ConvertTo-QuietYaml") { Require(!text.Contains("Error", StringComparison.Ordinal), "The YAML reduction kept the error: " + text); continue; }
                using var parsed = JsonDocument.Parse(text);
                string? kept = parsed.RootElement.TryGetProperty("Error", out JsonElement value) ? value.GetProperty("Code").GetString() : null;
                Require(kept == code, error + ": " + text);
            }
            return Task.CompletedTask;
        });
    }

    /// <summary>Runs the projection, budget and receipt cases on the shared runspace.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace exposing the delivery cmdlets.</param>
    internal static async Task RunMoreAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        // An offline result whose projection, outcome and sources the caller chooses.
        const string Shaped = "param($projection, $outcome, $sources) [pscustomobject][ordered]@{SchemaVersion=1;Outcome=$outcome;Data=@(1,2);InvocationId='t';Context='c';Error=$null;"
            + "Completeness=[pscustomobject]@{Source=$true;Analysis=$true};Measurement=[pscustomobject]@{Status='CountersOnly';OutputBytes=$null;OutputTokens=$null;ReductionBytes=$null;StorageError=$null};"
            + "Deliveries=[Collections.Generic.List[object]]::new();Internal=@{Sources=$sources;Request=@{Projection=$projection};Offline=$true}}";
        object Result(string projection, string outcome = "'Success'", string sources = "[ordered]@{}") =>
            DeliveryCmdletCases.Script(runspace, "& {" + Shaped + "} (" + projection + ") (" + outcome + ") (" + sources + ")").Single();
        string Json(object result) => (string)DeliveryCmdletCases.Script(runspace, "param($r) ConvertTo-QuietJson $r -Tokenizer off", result).Single().BaseObject;

        await run("a delivery projection collapses nothing, one value or several values the way a script block returns them", () =>
        {
            foreach (var (projection, data) in new[]
            {
                ("{}", "null"), ("{ $null }", "null"), ("{ 'one' }", "\"one\""), ("{ [pscustomobject]@{ A = 1 } }", "{\"A\":1}"),
                ("{ 1; [pscustomobject]@{ B = 2 }; $null }", "[1,{\"B\":2},null]"),
            })
            {
                using var parsed = JsonDocument.Parse(Json(Result(projection)));
                Require(parsed.RootElement.GetProperty("Data").GetRawText() == data, projection + ": " + parsed.RootElement.GetProperty("Data").GetRawText());
            }
            foreach (string sources in new[] { "$null", "@()" })
                Require(Json(Result("$null", sources: sources)).Contains("\"Outcome\":\"Success\"", StringComparison.Ordinal), "Sources " + sources + " were not delivered");
            return Task.CompletedTask;
        });

        await run("a reduction that still exceeds the budget fails, and a result accepts only its tracked number of representations", () =>
        {
            DeliveryCmdletCases.Expect(runspace, "OutputBudgetTooSmall", "param($r) ConvertTo-QuietJson $r -MaxOutputBytes 256 -Tokenizer off", Result("$null", "'" + new string('O', 300) + "'"));
            System.Collections.IDictionary values = Quietly.ConfigurationService.Snapshot(Directory.GetCurrentDirectory()).Values;
            object? limit = values["delivery.maxTrackedRepresentations"];
            values["delivery.maxTrackedRepresentations"] = 1;
            try
            {
                object result = Result("$null");
                Json(result);
                Json(result);
                DeliveryCmdletCases.Expect(runspace, "DeliveryRepresentationLimit", "param($r) ConvertTo-QuietYaml $r -Tokenizer off", result);
            }
            finally { values["delivery.maxTrackedRepresentations"] = limit; }
            return Task.CompletedTask;
        });

        await run("result metadata reads sources that are not a map and names a handler only when one is set", () =>
        {
            const string Execution = "Execution=@{State='Finalized';ElapsedMs=0;CallbackMs=0;Children=0;EffectStatus='Observed';Native=$null;Issues=@()};Error=@()";
            foreach (var (internals, handler) in new[] { ("@{Sources=@(1);Handler=$false}", (string?)null), ("@{Sources=$null;Handler=@{Id='h';ModuleVersion='1.2'}}", "h") })
            {
                object result = DeliveryCmdletCases.Script(runspace, "[pscustomobject]@{InvocationId='t';Outcome='Success';" + Execution + ";Internal=" + internals + "}").Single();
                System.Collections.IDictionary metadata = ResultMetadata.Get(result);
                Require(Equals(metadata["HandlerId"], handler) && metadata.Contains("Sources"), internals + ": " + metadata["HandlerId"]);
            }
            return Task.CompletedTask;
        });

        await run("Read-QuietArguments reads a null argument list as an empty one", () =>
        {
            DeliveryCmdletCases.Expect(runspace, "MissingExecutable", "Read-QuietArguments -Arguments $null");
            return Task.CompletedTask;
        });
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
