using System.Collections;
using System.Management.Automation;
using Quietly;
using Quietly.Cmdlets;

/// <summary>The facade argument parser against literal expectations: every refusal, watch intervals, replay, script export, recall options and native forms.</summary>
internal static class ArgumentParseCases
{
    /// <summary>Registers the cases; the session configuration must already be initialised.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        string directory = Directory.GetCurrentDirectory();
        ScriptBlock block = ScriptBlock.Create("$null");

        await run("the facade parser refuses each malformed request with its stable code", () =>
        {
            (string Code, object?[] Arguments)[] refusals =
            [
                ("UnknownQuietOption: -Nope", ["-Nope", "x"]),
                ("MissingQuietOptionValue: Mode", ["-Mode"]),
                ("CallbackMustBeScriptBlock: StdOut", ["-StdOut", "text", "exe"]),
                ("CallbackMustBeScriptBlock: StdErr", ["-StdErr", 1, "exe"]),
                ("RecallReplayCannotExecute", ["-RecallId", "r", "-Output", block, "exe"]),
                ("RecallReplayCannotExecute", ["-RecallId", "r", "-Output", block, "-Mode", "Agent"]),
                ("RecallAnalysisCallbackRequired", ["-RecallId", "r"]),
                ("MissingExecutable", ["-AsObject"]),
                ("MissingExecutable", ["-AsObject:"]),
                ("UnexpectedArgumentsAfterArgumentList", ["-ArgumentList", new object[] { "a" }, "exe", "extra"]),
                ("QuietFactoryConflict: Data", ["-Data", 1, "-DataFactory", block, "exe"]),
                ("QuietFactoryMustBeScriptBlock: StateFactory", ["-StateFactory", "text", "exe"]),
                ("WatchCannotCaptureRecall", ["-Watch", "1s", "-AsObject", "-SaveRecall", "exe"]),
                ("WatchCannotCaptureRecall", ["-WatchOnKeypress", "-AsObject", "-Recall", "exe"]),
                ("QuietScriptUnsupportedOption: RecallName", ["-Script", "s.ps1", "-RecallName", "n", "exe"]),
                ("QuietScriptUnsupportedOption: Zip", ["-Script", "s.ps1", "-Zip", "exe"]),
                ("AllowPartialRequiresReplay", ["-AllowPartial", "exe"]),
                ("SaveRecallRequiresExplicitAsObject", ["-SaveRecall", "exe"]),
                ("InvalidRecallName", ["-RecallName", "n", "exe"]),
                ("InvalidRecallName", ["-AsObject", "-Recall", "-RecallName", " ", "exe"]),
                ("InvalidRecallName", ["-AsObject", "-Recall", "-RecallName", new string('n', 257), "exe"]),
                ("RecallRootRequiresSaveOrReplay", ["-RecallRoot", "r", "exe"]),
                ("ZipRequiresSaveRecall", ["-Zip", "exe"]),
                ("InvalidRecallCompression", ["-AsObject", "-SaveRecall", "-Compress", "1", "exe"]),
                ("InvalidRecallCompression", ["-AsObject", "-SaveRecall", "-Zip", "-Compress", "10", "exe"]),
                ("RecallRequiresExplicitAsObject", ["-Recall", "exe"]),
                ("RecallRequiresExplicitAsObject", ["-AsObject", "-RecallMaxBytes", "1KiB", "exe"]),
                ("RecallRequiresExplicitAsObject", ["-AsObject", "-RecallPolicy", "Tail", "exe"]),
                ("InputOptionsAreExclusive", ["-InputText", "a", "-InputBytes", new byte[] { 1 }, "exe"]),
                ("EmptyExplicitContext", ["-C", " ", "exe"]),
                ("EmptyRecordDelimiter", ["-RecordDelimiter", "", "exe"]),
                ("QuietOptionsMustPrecedeExecutable", ["exe", block]),
                ("QuietOptionsMustPrecedeExecutable", ["exe", new Hashtable()]),
                ("MaxLinesRequiresUI", ["-AsObject", "-MaxLines", 2, "exe"]),
                ("InvalidTransportOrStreamMode", ["-Transport", "Bogus", "exe"]),
            ];
            foreach (var (code, arguments) in refusals)
            {
                try { ReadQuietArgumentsCommand.Parse(arguments, directory, directory); throw new Exception("Accepted: " + code); }
                catch (InvalidOperationException error) when (error.Message == code) { }
                catch (InvalidOperationException error) { throw new Exception(code + " became " + error.Message); }
            }
            foreach (string interval in new[] { "x", "0s", "5m", "200", "-1s", "ms", "2147483648ms", "2147484s", " 1s" })
            {
                try { ReadQuietArgumentsCommand.Parse(["-Watch", interval, "exe"], directory, directory); throw new Exception("Accepted interval: " + interval); }
                catch (InvalidOperationException error) when (error.Message.StartsWith("InvalidWatchInterval: use a positive number", StringComparison.Ordinal)) { }
            }
            return Task.CompletedTask;
        });

        await run("the facade parser reads intervals, switches, replay options, script exports, recall options and native forms", () =>
        {
            foreach (var (interval, milliseconds) in new[] { ("200ms", 200.0), ("2S", 2000.0), ("1s", 1000.0), ("2147483647ms", 2147483647.0), ("2147483s", 2147483000.0) })
                Require((TimeSpan)ReadQuietArgumentsCommand.Parse(["-AsObject", "-Watch", interval, "exe"], directory, directory)["Watch"]! == TimeSpan.FromMilliseconds(milliseconds), "Interval " + interval);

            Hashtable switches = ReadQuietArgumentsCommand.Parse(["-C", "ctx", "-AsObject:", false, "-AsJson:true", "-UI:false", "--", "-exe"], directory, directory);
            Require(switches["AsObject"] is false && switches["AsJson"] is true && switches["UI"] is false && Equals(switches["Context"], "ctx") && Equals(switches["FilePath"], "-exe"),
                "Switch forms: " + string.Join(",", switches.Keys.Cast<string>().Order()));

            Hashtable replay = ReadQuietArgumentsCommand.Parse(["-RecallId", "r", "-Output", block, "-State", new Hashtable(), "-AsJson", "-RecallRoot", "root"], directory, directory);
            var forwarded = (Hashtable)replay["ReplayOptions"]!;
            Require(forwarded.Count == 2 && forwarded.ContainsKey("Output") && forwarded.ContainsKey("State") && !replay.ContainsKey("InvocationPolicy"), "Replay options: " + string.Join(",", forwarded.Keys.Cast<string>()));

            Hashtable script = ReadQuietArgumentsCommand.Parse(["-Script", "s.ps1", "-Mode", "Agent", "exe", "a"], directory, directory);
            Require(Equals(script["Script"], "s.ps1") && !script.ContainsKey("TerminalSize") && !script.ContainsKey("InvocationPolicy"), "The script export kept the defaults");

            Hashtable defaults = ReadQuietArgumentsCommand.Parse(["-AsObject", "-Recall", "exe"], directory, directory);
            var options = (RecallOptions)defaults["RecallOptions"]!;
            Require(options.MaximumBytes == RecallOptions.DefaultMaximum, "Default recall size: " + options.MaximumBytes);
            Hashtable explicitRecall = ReadQuietArgumentsCommand.Parse(["-AsObject", "-Recall", "-RecallName", "n", "-RecallMaxBytes", "1KiB", "-RecallPolicy", "Tail", "exe"], directory, directory);
            var chosen = (RecallOptions)explicitRecall["RecallOptions"]!;
            Require(chosen.MaximumBytes == 1024 && chosen.Policy.ToString() == "Tail", "Explicit recall options: " + chosen.MaximumBytes + " " + chosen.Policy);
            Hashtable zip = ReadQuietArgumentsCommand.Parse(["-AsObject", "-SaveRecall", "-RecallName", "n", "-RecallRoot", "r", "-Zip", "-Compress", "9", "exe"], directory, directory);
            Require(zip["Compress"] is 9, "The compression level was not parsed");

            var colon = new PSObject("-name:");
            colon.Properties.Add(new PSNoteProperty("<CommandParameterName>", "name"));
            var bare = new PSObject("-tail:");
            Hashtable native = ReadQuietArgumentsCommand.Parse(["exe", new object?[] { "a", null, 2 }, colon, "value", null, bare], directory, directory);
            Require(string.Join("|", (string[])native["ArgumentList"]!) == "a|2|-name:value|-tail:", "Native forms: " + string.Join("|", (string[])native["ArgumentList"]!));
            Hashtable listed = ReadQuietArgumentsCommand.Parse(["-ArgumentList", new object[] { "x", 1 }, "exe"], directory, directory);
            Require(string.Join("|", (string[])listed["ArgumentList"]!) == "x|1", "An explicit argument list changed");
            Hashtable named = ReadQuietArgumentsCommand.Parse(["-FilePath", "named", "-ArgumentList", new object[] { "y" }], directory, directory);
            Require(Equals(named["FilePath"], "named"), "An explicit file path was replaced");
            Require(Convert.ToString(ReadQuietArgumentsCommand.Parse([5, "a"], directory, directory)["FilePath"]) == "5", "A non-text executable was read as an option");
            Require(ReadQuietArgumentsCommand.InteractiveConsole(true, "ConsoleHost", false, false), "An attached console was not interactive");
            foreach (var (topLevel, host, input, output) in new[] { (false, "ConsoleHost", false, false), (true, "Default Host", false, false), (true, "ConsoleHost", true, false), (true, "ConsoleHost", false, true) })
                Require(!ReadQuietArgumentsCommand.InteractiveConsole(topLevel, host, input, output), $"Interactive console: {topLevel} {host} {input} {output}");
            return Task.CompletedTask;
        });
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
