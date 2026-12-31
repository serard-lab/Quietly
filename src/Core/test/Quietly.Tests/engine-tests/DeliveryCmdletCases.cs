using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Property, fuzz and contract cases for the compiled delivery cmdlets, driven through a real PowerShell runspace.</summary>
internal static class DeliveryCmdletCases
{
    /// <summary>Fixed seed retained so any failing generated value can be replayed deterministically.</summary>
    private const int Seed = 20261110;

    /// <summary>Script that builds a minimal offline local result around the supplied data.</summary>
    private const string NewResult = "param($data) [pscustomobject][ordered]@{SchemaVersion=1;Outcome='Success';Data=$data;InvocationId='t';Context='c';Error=@();"
        + "Completeness=[pscustomobject]@{Source=$true;Analysis=$true};Measurement=[pscustomobject]@{Status='CountersOnly';OutputBytes=$null;OutputTokens=$null;ReductionBytes=$null;StorageError=$null};"
        + "Deliveries=[Collections.Generic.List[object]]::new();Internal=@{Sources=[ordered]@{};Request=@{};Offline=$true}}";

    /// <summary>Runs every delivery cmdlet case.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="root">Module root containing the pinned resources.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, string root)
    {
        QuietSession.Initialize(root);
        var state = InitialSessionState.CreateDefault2();
        foreach (var (name, type) in new (string, Type)[] {
            ("Out-QuietResult", typeof(OutQuietResultCommand)), ("ConvertTo-QuietJson", typeof(ConvertToQuietJsonCommand)),
            ("ConvertTo-QuietYaml", typeof(ConvertToQuietYamlCommand)), ("Get-QuietSetting", typeof(GetQuietSettingCommand)),
            ("Read-QuietArguments", typeof(ReadQuietArgumentsCommand)), ("New-QuietCall", typeof(NewQuietCallCommand)),
            ("Invoke-QuietCall", typeof(InvokeQuietCallCommand)), ("Export-QuietCallScript", typeof(ExportQuietCallScriptCommand)), ("Invoke-QuietRecall", typeof(InvokeQuietRecallCommand)),("Register-QuietHandler", typeof(RegisterQuietHandlerCommand)), ("Unregister-QuietHandler", typeof(UnregisterQuietHandlerCommand)),
            ("Get-QuietHandler", typeof(GetQuietHandlerCommand)), ("Resolve-QuietHandler", typeof(ResolveQuietHandlerCommand)),
            ("Register-QuietOutputHandler", typeof(RegisterQuietOutputHandlerCommand)), ("Unregister-QuietOutputHandler", typeof(UnregisterQuietOutputHandlerCommand)),
            ("Get-QuietOutputHandler", typeof(GetQuietOutputHandlerCommand)),
            ("Get-QuietlyGain", typeof(GetQuietlyGainCommand)), ("Repair-QuietlyMeasurementPrivacy", typeof(RepairQuietlyMeasurementPrivacyCommand)),
            ("Add-QuietAgentInstruction", typeof(AddQuietAgentInstructionCommand)), ("Get-QuietAgentInstruction", typeof(GetQuietAgentInstructionCommand)), ("New-QuietModule", typeof(NewQuietModuleCommand)) })
            state.Commands.Add(new SessionStateCmdletEntry(name, type, null));
        using Runspace runspace = RunspaceFactory.CreateRunspace(state);
        runspace.Open();
        run = new CaseSetup(() => CaseSetup.Settings["telemetry.enabled"] = false).Wrap(run);
        await InvocationCmdletCases.RunAsync(run, runspace);
        await WatchCmdletCases.RunAsync(run, runspace);
        await WatchFilterCases.RunAsync(run);
        await WatchChangeCases.RunAsync(run);
        await NativeCmdletCases.RunAsync(run, runspace);
        await InvocationResultCases.RunAsync(run, runspace);
        await InvocationResultCases.RunUnitsAsync(run, runspace);
        await ResultHandlerCases.RunAsync(run, runspace);
        await ArgumentParseCases.RunAsync(run);
        await CallObjectCases.RunAsync(run, runspace);
        await DeliveryEdgeCases.RunAsync(run, runspace);
        await DeliveryEdgeCases.RunMoreAsync(run, runspace);
        await ScriptCmdletCases.RunAsync(run, runspace);
        await RecallReplayCases.RunAsync(run, runspace);
        await GainCmdletCases.RunAsync(run, runspace);
        await AgentScaffoldCases.RunAsync(run, runspace);

        await run("delivery counts the exact tokens of the delivered text and deduplicates receipts", () =>
        {
            object result = Result(runspace, new Dictionary<string, object> { ["Label"] = "é漢字😀" });
            string text = (string)Script(runspace, "param($r) Out-QuietResult $r -Tokenizer o200k_base", result).Single().BaseObject;
            long expected = Convert.ToInt64(Script(runspace, "param($t) [Microsoft.ML.Tokenizers.TiktokenTokenizer]::CreateForEncoding('o200k_base',$null,$null).CountTokens($t)", text).Single().BaseObject);
            var measurement = Member(result, "Measurement") as PSObject
                ?? throw new InvalidOperationException("Delivery measurement is missing or is not a PowerShell object");
            Require(Convert.ToInt64(measurement.Properties["OutputTokens"].Value) == expected && expected > 0, "Delivered token count differs from the independent count");
            Require(Convert.ToInt32(measurement.Properties["OutputBytes"].Value) == Encoding.UTF8.GetByteCount(text), "Delivered byte count differs from the UTF-8 size");
            // No native business sources: the reduction is exactly the negated delivery size.
            Require(Convert.ToInt64(measurement.Properties["ReductionBytes"].Value) == -Encoding.UTF8.GetByteCount(text), "Reduction is not the negated delivery size");
            string id = (string)Script(runspace, "param($r) $r.Deliveries[0].DeliveryId", result).Single().BaseObject;
            Script(runspace, "param($r) $null=Out-QuietResult $r -Tokenizer o200k_base", result);
            Require((bool)Script(runspace, "param($r) $r.Deliveries[0].AlreadyDelivered", result).Single().BaseObject, "Second identical delivery was not recognized");
            Require((string)Script(runspace, "param($r) $r.Deliveries[0].DeliveryId", result).Single().BaseObject == id, "Receipt identity changed");
            return Task.CompletedTask;
        });

        await run("a tokenizer is built with its version label and splits text like the library's own count", () =>
        {
            // Load bypasses the process-wide cache, so this case builds the counter whichever case ran before.
            var (count, version) = Quietly.Cmdlets.DeliveryTokenizers.Load("o200k_base");
            Require(System.Text.RegularExpressions.Regex.IsMatch(version, @"\AMicrosoft\.ML\.Tokenizers/[0-9]+(\.[0-9]+){3}\z"), "The version label changed: " + version);
            // The count of "\n//" depends on the pre-tokenization step: without it, merges cross the boundary.
            foreach (string text in new[] { "\n//", "é漢字😀", "" })
            {
                int expected = Convert.ToInt32(Script(runspace, "param($t) [Microsoft.ML.Tokenizers.TiktokenTokenizer]::CreateForEncoding('o200k_base',$null,$null).CountTokens($t)", text).Single().BaseObject);
                Require(count(text) == expected, $"Counted {count(text)} tokens, not {expected}");
            }
            return Task.CompletedTask;
        });

        await run("delivery tokenizer off leaves tokens unknown", () =>
        {
            object result = Result(runspace, new Dictionary<string, object> { ["a"] = 1 });
            Script(runspace, "param($r) $null=Out-QuietResult $r -Tokenizer off", result);
            object measurement = Member(result, "Measurement")
                ?? throw new InvalidOperationException("Delivery measurement is missing");
            Require(Member(measurement, "OutputTokens") is null, "Tokens reported although the tokenizer is off");
            return Task.CompletedTask;
        });

        await run("delivery projection bounds collections for generated sizes and keeps valid JSON", () =>
        {
            var random = new Random(Seed);
            for (int round = 0; round < 40; round++)
            {
                int count = random.Next(0, 30), limit = random.Next(0, 12);
                object[] items = Enumerable.Range(0, count).Select(index => (object)index).ToArray();
                object result = Result(runspace, new Dictionary<string, object> { ["Items"] = items });
                string text = (string)Script(runspace, "param($r,$m) Out-QuietResult $r -MaxItems $m -MaxOutputBytes 65536 -Tokenizer off", result, limit).Single().BaseObject;
                using var parsed = System.Text.Json.JsonDocument.Parse(text);
                var truncation = parsed.RootElement.GetProperty("Truncation");
                // Independent oracle: a dictionary of one key and a list of `count` entries.
                bool dictionaryCut = limit < 1;
                bool listCut = count > limit;
                Require(truncation.GetProperty("Applied").GetBoolean() == (dictionaryCut || listCut), $"Truncation flag wrong for count={count} limit={limit}");
                if (!dictionaryCut)
                {
                    var data = parsed.RootElement.GetProperty("Data");
                    int length = data.GetProperty("Items").GetArrayLength();
                    Require(length == Math.Min(count, limit), $"Projected length {length} for count={count} limit={limit}");
                }
            }
            return Task.CompletedTask;
        });

        await run("delivery never splits a surrogate pair when shortening a string", () =>
        {
            string value = new string('a', 2047) + "😀" + "b";
            object result = Result(runspace, new Dictionary<string, object> { ["S"] = value });
            string text = (string)Script(runspace, "param($r) Out-QuietResult $r -MaxOutputBytes 4096 -Tokenizer off", result).Single().BaseObject;
            using var parsed = System.Text.Json.JsonDocument.Parse(text);
            string shortened = parsed.RootElement.GetProperty("Data").GetProperty("S").GetString()!;
            Require(shortened == new string('a', 2047) + "…", "Shortened string kept half of a surrogate pair");
            return Task.CompletedTask;
        });

        await run("delivery falls back to a minimal envelope when the budget is exceeded", () =>
        {
            object result = Result(runspace, new Dictionary<string, object> { ["S"] = new string('x', 900) });
            string text = (string)Script(runspace, "param($r) Out-QuietResult $r -MaxOutputBytes 300 -Tokenizer off", result).Single().BaseObject;
            using var parsed = System.Text.Json.JsonDocument.Parse(text);
            Require(parsed.RootElement.GetProperty("Data").ValueKind == System.Text.Json.JsonValueKind.Null && parsed.RootElement.GetProperty("Truncation").GetProperty("Reason").GetString() == "OutputBudget", "Budget fallback envelope missing");
            Require(Encoding.UTF8.GetByteCount(text) <= 300, "Fallback exceeded the budget");
            return Task.CompletedTask;
        });

        await run("delivery rejects exclusive formats and invalid budgets with stable codes", () =>
        {
            object result = Result(runspace, new Dictionary<string, object>());
            Expect(runspace, "OutputFormatsAreExclusive", "param($r) Out-QuietResult $r -AsJson -AsYaml", result);
            Expect(runspace, "InvalidDeliveryBudget", "param($r) Out-QuietResult $r -MaxOutputBytes 255", result);
            Expect(runspace, "InvalidDeliveryBudget", "param($r) Out-QuietResult $r -MaxItems -1", result);
            return Task.CompletedTask;
        });

        await run("delivery without a budget hands every item, every character and every node over, in JSON and in YAML", () =>
        {
            // Well over each default: 20 items, 2048 characters of one text, 256 of an error, 512 nodes, 4096 YAML nodes and 4096 bytes.
            object[] items = Enumerable.Range(0, 5000).Select(index => (object)index).ToArray();
            string longText = new string('t', 3000), longError = new string('e', 400);
            // The second argument of the script is the message of the one error the result holds.
            string withError = NewResult.Replace("Error=@();", "Error=@([pscustomobject]@{Code='C';Message=$args[0]});", StringComparison.Ordinal);
            object result = Script(runspace, withError, new Dictionary<string, object> { ["Items"] = items, ["Text"] = longText }, longError).Single();
            foreach (string command in new[] { "Out-QuietResult $r -NoBudget -Tokenizer off", "ConvertTo-QuietJson $r -NoBudget -Tokenizer off" })
            {
                string text = (string)Script(runspace, "param($r) " + command, result).Single().BaseObject;
                using var parsed = System.Text.Json.JsonDocument.Parse(text);
                var data = parsed.RootElement.GetProperty("Data");
                Require(data.GetProperty("Items").GetArrayLength() == 5000 && data.GetProperty("Items")[4999].GetInt32() == 4999, command + " cut the items");
                Require(data.GetProperty("Text").GetString() == longText && parsed.RootElement.GetProperty("Error")[0].GetProperty("Message").GetString() == longError, command + " cut a text");
                var truncation = parsed.RootElement.GetProperty("Truncation");
                Require(!truncation.GetProperty("Applied").GetBoolean() && truncation.GetProperty("Omitted").GetInt64() == 0 && truncation.GetProperty("OmittedExact").GetBoolean(), command + " reported a truncation");
                Require(Encoding.UTF8.GetByteCount(text) > 4096, command + " stayed within the default byte budget");
            }
            string yaml = (string)Script(runspace, "param($r) ConvertTo-QuietYaml $r -NoBudget -Tokenizer off", result).Single().BaseObject;
            Require(yaml.Contains(", 4999]", StringComparison.Ordinal) && yaml.Contains(longText, StringComparison.Ordinal) && yaml.Contains(longError, StringComparison.Ordinal) && yaml.Contains("Truncation: {Applied: false, Omitted: 0, OmittedExact: true}", StringComparison.Ordinal),
                "A YAML delivery without a budget was cut: " + yaml[..Math.Min(200, yaml.Length)].Replace("\n", "\\n"));
            // The same result with budgets as wide as a caller can set them: the node bound still cuts, which only -NoBudget lifts.
            string bounded = (string)Script(runspace, "param($r) Out-QuietResult $r -MaxItems 5000 -MaxOutputBytes 1000000 -Tokenizer off", result).Single().BaseObject;
            using var cut = System.Text.Json.JsonDocument.Parse(bounded);
            Require(cut.RootElement.GetProperty("Truncation").GetProperty("Applied").GetBoolean() && cut.RootElement.GetProperty("Data").GetProperty("Items")[4999].GetString() == "[StructureLimit]", "The node bound of a bounded delivery moved");
            // A small result with the same texts: the budgets of one text and of one error message cut them.
            object small = Script(runspace, withError, new Dictionary<string, object> { ["Text"] = longText }, longError).Single();
            using var shortened = System.Text.Json.JsonDocument.Parse((string)Script(runspace, "param($r) Out-QuietResult $r -MaxOutputBytes 1000000 -Tokenizer off", small).Single().BaseObject);
            Require(shortened.RootElement.GetProperty("Data").GetProperty("Text").GetString() == new string('t', 2048) + "…"
                && shortened.RootElement.GetProperty("Error")[0].GetProperty("Message").GetString() == new string('e', 256) + "…", "The text budgets of a bounded delivery moved");
            Expect(runspace, "YamlStructureLimit", "param($r) ConvertTo-QuietYaml $r -MaxItems 5000 -MaxOutputBytes 1000000 -Tokenizer off", result);
            // A projection callback is told, and receives budgets that cut nothing.
            object projected = Script(runspace, NewResult.Replace("Request=@{}", "Request=@{Projection={param($data,$limits) @{Told=$limits.NoBudget;Items=$limits.MaxItems;Bytes=$limits.MaxOutputBytes}}}", StringComparison.Ordinal), 1).Single();
            string told = (string)Script(runspace, "param($r) Out-QuietResult $r -NoBudget -Tokenizer off", projected).Single().BaseObject;
            Require(told.Contains("\"Told\":true", StringComparison.Ordinal) && told.Contains("\"Items\":2147483647", StringComparison.Ordinal) && told.Contains("\"Bytes\":2147483647", StringComparison.Ordinal), "A projection was not told of the lifted budgets: " + told);
            string untold = (string)Script(runspace, "param($r) Out-QuietResult $r -Tokenizer off", projected).Single().BaseObject;
            Require(untold.Contains("\"Told\":false", StringComparison.Ordinal) && untold.Contains("\"Items\":20", StringComparison.Ordinal) && untold.Contains("\"Bytes\":4096", StringComparison.Ordinal), "A projection lost its budgets: " + untold);
            return Task.CompletedTask;
        });

        await run("delivery refuses a budget that is both set and lifted, and keeps one that a false switch leaves alone", () =>
        {
            object result = Result(runspace, new Dictionary<string, object> { ["Items"] = Enumerable.Range(0, 30).Select(index => (object)index).ToArray() });
            foreach (string budget in new[] { "-MaxItems 5", "-MaxOutputBytes 300", "-MaxItems 5 -MaxOutputBytes 300" })
                foreach (string command in new[] { "Out-QuietResult", "ConvertTo-QuietJson", "ConvertTo-QuietYaml" })
                    Expect(runspace, "NoBudgetConflict: -NoBudget lifts -MaxItems and -MaxOutputBytes. Set the budgets or lift them, not both.", $"param($r) {command} $r -NoBudget {budget}", result);
            string kept = (string)Script(runspace, "param($r) Out-QuietResult $r -NoBudget:$false -MaxItems 5 -MaxOutputBytes 65536 -Tokenizer off", result).Single().BaseObject;
            using var parsed = System.Text.Json.JsonDocument.Parse(kept);
            Require(parsed.RootElement.GetProperty("Data").GetProperty("Items").GetArrayLength() == 5 && parsed.RootElement.GetProperty("Truncation").GetProperty("Omitted").GetInt64() == 25, "A switch set to false lifted the budget");
            return Task.CompletedTask;
        });

        await run("delivery emits YAML with the same identity and flags only", () =>
        {
            object result = Result(runspace, new Dictionary<string, object> { ["Name"] = "value" });
            string text = (string)Script(runspace, "param($r) ConvertTo-QuietYaml $r -Tokenizer off", result).Single().BaseObject;
            // Compact rendering: plain keys, LF only, implicit document markers, flow style for scalar-only containers.
            Require(text.StartsWith("SchemaVersion: 1\n", StringComparison.Ordinal) && text.Contains("\nData: {Name: value}\n") && text.Contains("Completeness: {Source: true, Analysis: true}"), "YAML delivery shape changed: " + text.Replace("\n", "\\n"));
            Require(!text.Contains('\r') && !text.StartsWith("---", StringComparison.Ordinal) && !text.EndsWith("...", StringComparison.Ordinal), "YAML delivery framing changed: " + text.Replace("\n", "\\n"));
            Require((string)Script(runspace, "param($r) $r.Deliveries[0].Format", result).Single().BaseObject == "yaml", "YAML format not recorded");
            return Task.CompletedTask;
        });
    }

    /// <summary>Builds an offline local result around CLR data.</summary>
    private static object Result(Runspace runspace, object data) => Script(runspace, NewResult, data).Single();

    /// <summary>Reads a member of a PowerShell object.</summary>
    internal static object? Member(object container, string name) => PSObject.AsPSObject(container).Properties[name]?.Value;

    /// <summary>Runs a script block with positional arguments and returns its output.</summary>
    internal static List<PSObject> Script(Runspace runspace, string script, params object[] arguments)
    {
        using var shell = PowerShell.Create(runspace);
        shell.AddScript(script);
        foreach (object argument in arguments) shell.AddArgument(argument);
        List<PSObject> output = shell.Invoke().ToList();
        // A statement-terminating cmdlet error inside a script is recorded, not thrown.
        if (shell.Streams.Error.Count > 0) throw shell.Streams.Error[0].Exception ?? new InvalidOperationException(shell.Streams.Error[0].ToString());
        return output;
    }

    /// <summary>Requires a failure reported by the cmdlet itself, whose error identifier is the code of its message.</summary>
    /// <param name="runspace">Runspace exposing the cmdlet.</param>
    /// <param name="cmdlet">Cmdlet class expected to report the failure.</param>
    /// <param name="script">Script that fails.</param>
    /// <param name="arguments">Positional script arguments.</param>
    internal static void ExpectReported(Runspace runspace, Type cmdlet, string script, params object[] arguments)
    {
        using var shell = PowerShell.Create(runspace);
        shell.AddScript(script);
        foreach (object argument in arguments) shell.AddArgument(argument);
        ErrorRecord? record = null;
        try { shell.Invoke(); if (shell.Streams.Error.Count > 0) record = shell.Streams.Error[0]; }
        catch (RuntimeException error) { record = error.ErrorRecord; }
        if (record is null) throw new InvalidOperationException(script + " did not fail");
        string expected = record.Exception.Message.Split(':')[0] + "," + cmdlet.FullName;
        if (record.FullyQualifiedErrorId != expected) throw new InvalidOperationException(script + " failed as " + record.FullyQualifiedErrorId + ", not " + expected);
    }

    /// <summary>Requires a terminating error whose innermost message is the code.</summary>
    internal static void Expect(Runspace runspace, string code, string script, params object[] arguments)
    {
        try { Script(runspace, script, arguments); }
        catch (Exception error) when (ConfigurationService.Innermost(error).Message.StartsWith(code, StringComparison.Ordinal)) { return; }
        throw new InvalidOperationException(script + " did not fail with " + code);
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
