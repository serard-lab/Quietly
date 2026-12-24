using System.Collections;
using System.Collections.Specialized;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text.Json;
using Quietly;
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
                // A non-list collection is true even when empty, so its first item is the error itself.
                ("[Collections.Generic.Queue[object]]::new()", "ConvertTo-QuietJson", ""),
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
            object detailed = DeliveryCmdletCases.Script(runspace, "[pscustomobject]@{InvocationId='t';Outcome='Success';" + Execution + ";Internal=@{Sources=[ordered]@{i=[pscustomobject]@{InvocationId='i';Role='Business';"
                + "StdoutBytesRead=1;StderrBytesRead=1;TerminalBytesRead=$null;StdinBytesWritten=0;Complete=$true}};Request=@{FilePath='/x/tool';Role='Probe'};Handler=@{Id='h';ModuleVersion='1.2'}}}").Single();
            System.Collections.IDictionary fields = ResultMetadata.Get(detailed);
            Require(Equals(fields["Command"], "tool") && Equals(fields["Role"], "Probe") && Equals(fields["ModuleVersion"], "1.2") && fields["Sources"] is System.Collections.IEnumerable listed && listed.Cast<object>().Count() == 1,
                "Result metadata lost the command, role, module version or sources");
            return Task.CompletedTask;
        });

        // A result whose identity, budget-relevant fields, sources, request and offline flag the caller chooses.
        // Like an engine result, it carries events only when the request collects them.
        const string Open = "param($outcome, $data, $errors, $sources, $request, $offline) [pscustomobject][ordered]@{SchemaVersion=1;Outcome=$outcome;Data=$data;InvocationId='inv';Context='ctx';"
            + "ExitCode=3;RequestedExitCode=4;Error=$errors;Events=@(if ($request.CollectEvents) { 'e' * 3000 });Execution=@{State='Finalized';ElapsedMs=0;CallbackMs=0;Children=0;EffectStatus='Observed';Native=$null;Issues=@()};"
            + "Completeness=[pscustomobject]@{Source=$true;Analysis=$true};Measurement=[pscustomobject]@{Status='CountersOnly';OutputBytes=$null;OutputTokens=$null;ReductionBytes=$null;StorageError='old'};"
            + "Deliveries=[Collections.Generic.List[object]]::new();Internal=@{Sources=$sources;Request=$request;Offline=$offline}}";
        object Opened(string outcome = "'Success'", string data = "@{K='v'}", string errors = "@()", string sources = "[ordered]@{}", string request = "@{}", string offline = "$true") =>
            DeliveryCmdletCases.Script(runspace, "& {" + Open + "} (" + outcome + ") (" + data + ") (" + errors + ") (" + sources + ") (" + request + ") (" + offline + ")").Single();
        string Deliver(object result, string options) => (string)DeliveryCmdletCases.Script(runspace, "param($r) ConvertTo-QuietJson $r -Tokenizer off " + options, result).Single().BaseObject;
        object? Get(object result, string expression) => DeliveryCmdletCases.Script(runspace, "param($r) " + expression, result).Single()?.BaseObject;
        int Bytes(string text) => System.Text.Encoding.UTF8.GetByteCount(text);

        await run("a delivery writes its whole envelope, cuts collected events like data and keeps a document that fills its budget exactly", () =>
        {
            const string Expected = "{\"SchemaVersion\":1,\"Outcome\":\"Success\",\"InvocationId\":\"inv\",\"Context\":\"ctx\",\"ExitCode\":3,\"RequestedExitCode\":4,\"Data\":{\"K\":\"v\"},"
                + "\"Completeness\":{\"Source\":true,\"Analysis\":true},\"Error\":[],\"Truncation\":{\"Applied\":false,\"Omitted\":0,\"OmittedExact\":true}}";
            string whole = Deliver(Opened(), "");
            Require(whole == Expected, "Envelope: " + whole);
            // The smallest budget is 256 bytes, so the exact-budget document carries a longer value.
            string wide = Deliver(Opened(data: "@{K=('v' * 100)}"), "");
            Require(Bytes(wide) > 256 && Deliver(Opened(data: "@{K=('v' * 100)}"), "-MaxOutputBytes " + Bytes(wide)) == wide, "A document of exactly the budget was reduced: " + wide);
            using var events = JsonDocument.Parse(Deliver(Opened(request: "@{CollectEvents=$true}"), "-MaxOutputBytes 65536"));
            Require(events.RootElement.GetProperty("Events")[0].GetString() == new string('e', 2048) + "…" && events.RootElement.GetProperty("Truncation").GetProperty("Applied").GetBoolean(),
                "Collected events were not cut at 2048 characters");
            string projected = (string)Get(Opened(request: "@{Projection={param($d,$o) [string]$o.MaxItems + '|' + [string]$o.MaxOutputBytes}}"), "ConvertTo-QuietJson $r -MaxItems 7 -MaxOutputBytes 9000 -Tokenizer off")!;
            Require(projected.Contains("\"Data\":\"7|9000\"", StringComparison.Ordinal), "The projection did not receive its budget: " + projected);
            Require(((string)Get(Opened(), "Out-QuietResult $r -AsJson -Tokenizer off")!).StartsWith("{", StringComparison.Ordinal), "An explicit JSON delivery was refused");
            var inner = new PSObject();
            inner.Properties.Add(new PSNoteProperty("A", 1));
            var outer = new PSObject();
            outer.Properties.Add(new PSNoteProperty("P", inner));
            Require(JsonText.Compress(new object[] { new object[] { 1 } }, 1) == "[\"System.Object[]\"]" && JsonText.Compress(outer, 1) == "{\"P\":\"" + inner + "\"}", "Nested values past the depth were written whole");
            return Task.CompletedTask;
        });

        await run("a reduced delivery keeps the first error, the exit codes and its format, and keeps or drops the error at the exact budget", () =>
        {
            const string Errors = "@(@{Code='E1';Message='m'}, @{Code='E2';Message='m'})";
            string reduced = Deliver(Opened("'Failure'", "@{K=('x' * 400)}", Errors), "-MaxOutputBytes 256");
            Require(reduced == "{\"SchemaVersion\":1,\"Outcome\":\"Failure\",\"Data\":null,\"Completeness\":{\"Source\":true,\"Analysis\":true},\"ExitCode\":3,\"RequestedExitCode\":4,"
                + "\"Truncation\":{\"Applied\":true,\"Reason\":\"OutputBudget\"},\"Error\":{\"Code\":\"E1\"}}", "Reduced envelope: " + reduced);
            string yaml = (string)Get(Opened("'Failure'", "@{K=('x' * 400)}", Errors), "ConvertTo-QuietYaml $r -MaxOutputBytes 256 -Tokenizer off")!;
            Require(yaml.StartsWith("SchemaVersion: 1\n", StringComparison.Ordinal) && yaml.Contains("Code: E1", StringComparison.Ordinal), "A reduced YAML delivery: " + yaml);

            // A long outcome keeps the reduced document above the smallest budget, so both exact boundaries are reachable.
            string outcome = "'" + new string('O', 200) + "'", data = "@{K=('x' * 1500)}", errors = "@(@{Code=('C' * 60);Message='m'})";
            string withError = Deliver(Opened(outcome, data, errors), "-MaxOutputBytes 1000");
            Require(withError.Contains("\"Error\"", StringComparison.Ordinal), "The reduction dropped an error that fitted: " + withError);
            Require(Deliver(Opened(outcome, data, errors), "-MaxOutputBytes " + Bytes(withError)) == withError, "An error that fills the budget exactly was dropped");
            string withoutError = Deliver(Opened(outcome, data, errors), "-MaxOutputBytes " + (Bytes(withError) - 1));
            Require(!withoutError.Contains("\"Error\"", StringComparison.Ordinal), "An error past the budget was kept");
            Require(Deliver(Opened(outcome, data, errors), "-MaxOutputBytes " + Bytes(withoutError)) == withoutError, "A reduced document that fills the budget exactly was refused");
            // YAML quotes less than JSON, so its boundaries come from its own reduced document.
            string Yaml(int budget) => (string)Get(Opened(outcome, data, errors), "ConvertTo-QuietYaml $r -MaxOutputBytes " + budget + " -Tokenizer off")!;
            string yamlWith = Yaml(1000);
            Require(yamlWith.Contains("Code: " + new string('C', 60), StringComparison.Ordinal), "The YAML reduction dropped an error that fitted: " + yamlWith);
            Require(Yaml(Bytes(yamlWith)) == yamlWith, "A YAML error that fills the budget exactly was dropped");
            string yamlWithout = Yaml(Bytes(yamlWith) - 1);
            Require(yamlWithout.StartsWith("SchemaVersion: 1\n", StringComparison.Ordinal) && !yamlWithout.Contains("Error", StringComparison.Ordinal), "A YAML reduction without its error: " + yamlWithout);
            return Task.CompletedTask;
        });

        await run("a delivery records its identity, format, tokens, status and reduction on the result, and its metadata once per representation", () =>
        {
            const string Source = "[ordered]@{i=[pscustomobject]@{InvocationId='i';Role='Business';StdoutBytesRead=4000;StderrBytesRead=1000;TerminalBytesRead=$null;StdinBytesWritten=0;Complete=$true}}";
            object result = Opened(sources: Source, offline: "$false");
            string text = (string)Get(result, "Out-QuietResult $r -Tokenizer o200k_base")!;
            string id = (string)Get(result, "$r.DeliveryId")!;
            Require(id.Length == 32 && id.All(char.IsAsciiHexDigitLower) && Equals(Get(result, "$r.AlreadyDelivered"), false), "Result identity: " + id);
            Require((bool)Get(result, "$m = $r.Measurement; $m.DeliveryId -eq $r.DeliveryId -and $m.AlreadyDelivered -eq $false -and $m.TokenProfile -eq 'o200k_base' -and $m.TokenVersion -like 'Microsoft.ML.Tokenizers/*' "
                + "-and $m.Status -eq 'Delivered' -and $null -eq $m.StorageError -and $r.Deliveries[0].Format -eq 'json'")!, "The measurement notes were not written");
            Require(Convert.ToInt64(Get(result, "$r.Measurement.ReductionBytes")) == 5000 - Bytes(text), "The reduction ignored the sources");
            object? metadata = Get(result, "@($r.Internal.DeliveryReceipts.Values)[0].Metadata");
            Require(Equals(Get(result, "@($r.Internal.DeliveryReceipts.Values)[0].Metadata.Truncated"), false), "An untruncated delivery was recorded as truncated");
            _ = Get(result, "Out-QuietResult $r -Tokenizer o200k_base");
            Require(ReferenceEquals(metadata, Get(result, "@($r.Internal.DeliveryReceipts.Values)[0].Metadata")) && Equals(Get(result, "$r.AlreadyDelivered"), true), "A repeated delivery rebuilt its metadata");
            object listed = Opened(sources: "@((" + Source + ").i)", offline: "$false");
            string listedText = Deliver(listed, "");
            Require(Convert.ToInt64(Get(listed, "$r.Measurement.ReductionBytes")) == 5000 - Bytes(listedText), "Listed sources were ignored");
            object truncated = Opened(request: "@{CollectEvents=$true}", offline: "$false");
            _ = Deliver(truncated, "");
            object reduced = Opened(data: "@{K=('x' * 400)}", offline: "$false");
            _ = Deliver(reduced, "-MaxOutputBytes 256");
            Require(Equals(Get(truncated, "@($r.Internal.DeliveryReceipts.Values)[0].Metadata.Truncated"), true) && Equals(Get(reduced, "@($r.Internal.DeliveryReceipts.Values)[0].Metadata.Truncated"), true),
                "A truncated or reduced delivery was recorded as complete");
            return Task.CompletedTask;
        });

        await run("a delivery saves its measurement once per database only for a live result, and a closed pipeline is not reported as a storage failure", () =>
        {
            System.Collections.IDictionary values = Quietly.ConfigurationService.Snapshot(Directory.GetCurrentDirectory()).Values;
            object? enabled = values["telemetry.enabled"], database = values["telemetry.database"];
            values["telemetry.enabled"] = true;
            try
            {
                DeliveryCmdletCases.Script(runspace, "$global:deliverySaves = 0; function global:Send-QuietRequest { param($h) $global:deliverySaves++ }");
                int Saves() => Convert.ToInt32(DeliveryCmdletCases.Script(runspace, "$global:deliverySaves").Single().BaseObject);
                object unsaved = Opened();
                _ = Deliver(unsaved, "");
                Require(Saves() == 0 && Equals(Get(unsaved, "$r.Measurement.Status"), "Delivered"), "An offline result was measured: " + Get(unsaved, "$r.Measurement.Status"));
                values["telemetry.enabled"] = false;
                _ = Deliver(Opened(offline: "$false"), "");
                Require(Saves() == 0, "A live result was measured with telemetry disabled");
                values["telemetry.enabled"] = true;
                object live = Opened(offline: "$false");
                _ = Deliver(live, "");
                _ = Deliver(live, "");
                Require(Saves() == 1, "A repeated delivery was saved again: " + Saves());
                values["telemetry.database"] = Path.Combine(Path.GetTempPath(), "other-" + Guid.NewGuid().ToString("N") + ".sqlite");
                _ = Deliver(live, "");
                Require(Saves() == 2, "A delivery to another database was not saved: " + Saves());
                DeliveryCmdletCases.Script(runspace, "function global:Send-QuietRequest { param($h) throw [Management.Automation.PipelineClosedException]::new('closed') }");
                object closed = Opened(offline: "$false");
                ErrorRecord? record = null;
                using (var shell = PowerShell.Create(runspace))
                {
                    shell.AddScript("param($r) ConvertTo-QuietJson $r -Tokenizer off").AddArgument(closed);
                    try { shell.Invoke(); if (shell.Streams.Error.Count > 0) record = shell.Streams.Error[0]; }
                    catch (RuntimeException error) { record = error.ErrorRecord; }
                }
                Require(!Equals(Get(closed, "$r.Measurement.Status"), "StorageUnavailable") && record?.FullyQualifiedErrorId != "closed,Quietly.Cmdlets.ConvertToQuietJsonCommand",
                    "A closed pipeline was handled as a storage failure: " + record?.FullyQualifiedErrorId);
                DeliveryCmdletCases.ExpectReported(runspace, typeof(OutQuietResultCommand), "param($r) Out-QuietResult $r -MaxItems -1", Opened());
            }
            finally
            {
                values["telemetry.enabled"] = enabled;
                values["telemetry.database"] = database;
                runspace.SessionStateProxy.InvokeProvider.Item.Remove("function:Send-QuietRequest", false);
            }
            return Task.CompletedTask;
        });

        await run("the tokenizers and the YAML library are verified before they load", () =>
        {
            string original = QuietSession.Root;
            string staged = Path.Combine(Path.GetTempPath(), "quiet-tokenizers-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(Path.Combine(staged, "resources"));
            File.Copy(Path.Combine(original, "resources", "dependencies.lock.json"), Path.Combine(staged, "resources", "dependencies.lock.json"));
            var configuration = QuietSession.Configuration;
            EngineConnection? engine = QuietSession.Engine;
            QuietSession.Initialize(staged);
            QuietSession.Configuration = configuration;
            try
            {
                // An encoding never loaded before cannot come from the cache, so the missing libraries must be found first.
                try { _ = DeliveryTokenizers.Get("r50k_base"); throw new Exception("Unverified tokenizers were loaded"); }
                catch (InvalidDataException error) when (error.Message == "DependencyIntegrityFailed: resources/tokenizers/Microsoft.Bcl.Memory.dll") { }
                DeliveryCmdletCases.Expect(runspace, "DependencyIntegrityFailed: resources/yaml/YamlDotNet.dll", "param($r) ConvertTo-QuietYaml $r -Tokenizer off", Opened());
            }
            finally
            {
                QuietSession.Initialize(original);
                QuietSession.Configuration = configuration;
                QuietSession.Engine = engine;
                Directory.Delete(staged, true);
            }
            return Task.CompletedTask;
        });

        await run("Read-QuietArguments reads a null argument list as an empty one", () =>
        {
            DeliveryCmdletCases.Expect(runspace, "MissingExecutable", "Read-QuietArguments -Arguments $null");
            return Task.CompletedTask;
        });

        await run("Read-QuietArguments reports its refusals itself and honours an interactive prompt only at the top level", () =>
        {
            DeliveryCmdletCases.ExpectReported(runspace, typeof(Quietly.Cmdlets.ReadQuietArgumentsCommand), "Read-QuietArguments -Arguments @('-Nope')");
            string Mode() => (string)DeliveryCmdletCases.Script(runspace, "(Read-QuietArguments -InteractivePrompt -Arguments @('dotnet')).InvocationPolicy.Mode").Single().BaseObject;
            Require(Mode() == "User", "A top-level prompt was not interactive: " + Mode());
            Quietly.Cmdlets.QuietCallState.Push(new Quietly.Cmdlets.QuietRuntime());
            try { Require(Mode() == "Script", "A nested call was read as an interactive prompt: " + Mode()); }
            finally { Quietly.Cmdlets.QuietCallState.Pop(); }
            return Task.CompletedTask;
        });
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
