using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Quietly;
using Quietly.Cmdlets;

/// <summary>The call object: its properties, the facade arguments it writes and what Start() returns or refuses.</summary>
internal static class CallObjectCases
{
    /// <summary>Fixed seed retained so any failing generated call can be replayed deterministically.</summary>
    private const int Seed = 20261229;

    // Written literally: the names, their order and their kind must not be read from the implementation.
    private static readonly string[] Switches = ["AsObject", "AsJson", "AsYaml", "Recall", "SaveRecall", "Zip", "AllowPartial", "UI", "CollectEvents", "MeasurePhases", "KeyPress", "NoBudget"];
    private static readonly string[] Blocks = ["OnOutput", "OnStdOut", "OnStdErr", "OnComplete", "Listeners"];
    private static readonly string[] Values =
    [
        "Mode", "OnOutput", "OnStdOut", "OnStdErr", "OnComplete", "Listeners", "Context", "Data", "State", "WorkingDirectory", "TimeoutSeconds", "DrainTimeoutSeconds", "Environment", "Transport",
        "Encoding", "StdOutEncoding", "StdErrEncoding", "InputText", "InputBytes", "InputPath", "Interaction", "RecordDelimiter", "RecordByte", "MaxRecordBytes", "MaxOutputBytes",
        "MaxItems", "Role", "HandlerId", "CancellationFile", "CancellationToken", "Projection", "Tokenizer", "FilePath", "ArgumentList", "TerminalSize",
        "SuccessExitCodes", "ReadBlockBytes", "RecallMaxBytes", "RecallPolicy", "RecallId", "RecallName", "RecallRoot", "Compress", "Script",
        "DataFactory", "StateFactory", "HandlerArguments", "MaxLines", "Timer", "LogFile", "Redact",
        "Watch", "OnWatch", "WatchSkip", "WatchSkipFromFile", "WatchOnly", "WatchOnlyFromFile", "WatchSettle",
    ];

    /// <summary>Runs every case of the call object.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace that exposes the compiled cmdlets under test.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        await run("a new call has one property per facade option, none of them set, and its own handler lists", () =>
        {
            PSObject call = New(runspace), other = New(runspace);
            Require(call.TypeNames[0] == "Quietly.Call" && call.Methods["Start"] is PSCodeMethod, "The call lost its type name or its method");
            Require(call.Properties.Select(property => property.Name).SequenceEqual([.. Switches, .. Values]), "Properties: " + string.Join(",", call.Properties.Select(property => property.Name)));
            foreach (PSPropertyInfo property in call.Properties)
            {
                bool blocks = Blocks.Contains(property.Name);
                Require(blocks ? property.Value is List<ScriptBlock> { Count: 0 } && !ReferenceEquals(property.Value, other.Properties[property.Name].Value) : property.Value is null, "Initial value of " + property.Name);
            }
            Require(CallMethods.Arguments(call).Length == 0, "A call without options wrote arguments");
            return Task.CompletedTask;
        });

        await run("property: a call writes exactly the options that are set, in one order, with their own values", () =>
        {
            var random = new Random(Seed);
            ScriptBlock block = ScriptBlock.Create("$null");
            // Empty and false values that are still values, next to a wrapped object, a list and a hashtable.
            object[] samples = [0, "", false, Array.Empty<object>(), new Hashtable(), PSObject.AsPSObject(5), new List<int> { 1, 2 }, "é漢"];
            object?[] sequences = [null, new List<ScriptBlock>(), Array.Empty<object>(), PSObject.AsPSObject(new ArrayList()), block, new List<ScriptBlock> { block, block }, new object[] { block }];
            object?[] flags = [null, true, false, 1, 0, new SwitchParameter(true), PSObject.AsPSObject(false)];
            bool[] written = [false, true, false, true, false, true, false];
            for (int round = 0; round < 400; round++)
            {
                PSObject call = New(runspace);
                var expected = new List<object?>();
                foreach (string option in Switches)
                {
                    int choice = random.Next(3) == 0 ? random.Next(flags.Length) : 0;
                    call.Properties[option].Value = flags[choice];
                    if (choice > 0) expected.Add("-" + option + (written[choice] ? ":True" : ":False"));
                }
                foreach (string option in Values)
                {
                    bool handler = Blocks.Contains(option);
                    object? value = handler ? sequences[random.Next(sequences.Length)] : random.Next(3) == 0 ? samples[random.Next(samples.Length)] : null;
                    call.Properties[option].Value = value;
                    if (value is not null && !(handler && Array.IndexOf(sequences, value) < 4)) expected.AddRange(["-" + option, value]);
                }
                object?[] actual = CallMethods.Arguments(call);
                Require(actual.Length == expected.Count && actual.Zip(expected).All(pair => pair.First is string text && pair.Second is string known ? text == known : ReferenceEquals(pair.First, pair.Second)),
                    "Round " + round + ": [" + string.Join(" ", actual) + "] is not [" + string.Join(" ", expected) + "]");
            }
            PSObject shortened = New(runspace);
            foreach (string name in new[] { "UI", "Mode" }) shortened.Properties.Remove(name);
            Require(CallMethods.Arguments(shortened).Length == 0, "A removed property was read");
            return Task.CompletedTask;
        });

        await run("a call configured over several statements parses to the request of the one-line call", () =>
        {
            string directory = Directory.GetCurrentDirectory();
            var call = (PSObject)DeliveryCmdletCases.Script(runspace, "$q = New-QuietCall; $q.FilePath = 'tool'; $q.ArgumentList = @('a', '-b'); $q.Encoding = 'utf16'; $q.AsObject = $true; $q.OnStdErr = { 'one' }; "
                + "$q.OnStdOut.Add({ 'first' }); $q.OnStdOut.Add({ 'second' }); $q.SuccessExitCodes = 0, 1; $q").Single();
            Hashtable request = ReadQuietArgumentsCommand.Parse(CallMethods.Arguments(call), directory, directory);
            Require(Equals(request["FilePath"], "tool") && ((string[])request["ArgumentList"]!).SequenceEqual(["a", "-b"]) && Equals(request["StdOutEncoding"], "Utf16") && request["AsObject"] is true, "The request changed");
            Require(QuietRuntime.NormalizeHandlers(request["OnStdOut"]).Select(block => block.ToString().Trim()).SequenceEqual(["'first'", "'second'"]) && QuietRuntime.NormalizeHandlers(request["OnStdErr"]).Length == 1
                && !request.ContainsKey("OnOutput") && !request.ContainsKey("Listeners"), "The handlers changed");
            return Task.CompletedTask;
        });

        await run("Start runs the facade of the imported module, returns its output as it is and keeps its refusals", () =>
        {
            string root = QuietSession.Root, name = QuietSession.ModuleName;
            try
            {
                QuietSession.Initialize(root, "Call.Stand_In");
                // The module stands in for the facade: it records its arguments and returns what the test asks for.
                DeliveryCmdletCases.Script(runspace, "New-Module -Name 'Call.Stand_In' -ScriptBlock { function Invoke-Quietly { $global:quietReceived = $args; & $global:quietAnswer } } | Import-Module -Global");
                string Answer(string answer, string read) => Convert.ToString(QuietRuntime.Unwrap(DeliveryCmdletCases.Script(runspace, "$global:quietAnswer = {" + answer + "}; $q = New-QuietCall; $q.FilePath = 'tool'; $q.Data = [pscustomobject]@{ Kept = 7 }; $q.AsObject = $false; "
                    + "$q.OnComplete.Add({ 1 }); $result = $q.Start(); " + read).Single()), System.Globalization.CultureInfo.InvariantCulture)!;
                Require(Answer("5", "($global:quietReceived | Where-Object { $_ -is [string] }) -join ' '") == "-AsObject:False -OnComplete -Data -FilePath tool", "Received: " + Answer("5", "$global:quietReceived -join ' '"));
                Require(Answer("5", "[string]$global:quietReceived[4].Kept + $global:quietReceived.Count + [object]::ReferenceEquals($global:quietReceived[2], $q.OnComplete)") == "77True", "The values were copied");
                Require(Answer("$global:quietOne = [pscustomobject]@{ A = 1 }; $global:quietOne", "[object]::ReferenceEquals($global:quietOne, $result)") == "True", "One result was wrapped or copied");
                Require(Answer("", "$null -eq $result") == "True" && Answer("1; 2; 3", "$result -join ','") == "1,2,3", "No result or several results changed");
                Require(Answer("5", "[string]$result + $q.Start() + $q.FilePath") == "55tool", "A call did not start twice");
                Require(Answer("5", "$global:quietAnswer = { throw 'StableCode: detail' }; try { $q.Start() } catch { $_.Exception.GetBaseException().Message }") == "StableCode: detail", "A refusal lost its code");
            }
            finally
            {
                // No cmdlet of Microsoft.PowerShell.Utility: a host started by the campaign cannot load that module.
                DeliveryCmdletCases.Script(runspace, "Remove-Module 'Call.Stand_In' -ErrorAction Ignore; foreach ($name in 'quietReceived', 'quietAnswer', 'quietOne') { $ExecutionContext.SessionState.PSVariable.Remove('global:' + $name) }");
                QuietSession.Initialize(root, name);
            }
            return Task.CompletedTask;
        });
    }

    private static PSObject New(Runspace runspace) => DeliveryCmdletCases.Script(runspace, "New-QuietCall").Single();

    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
