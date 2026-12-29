using System.Collections;
using System.Management.Automation;
using Quietly;
using Quietly.Cmdlets;

/// <summary>The facade argument parser against literal expectations: every refusal, watch intervals, replay, script export, recall options and native forms.</summary>
internal static class ArgumentParseCases
{
    /// <summary>Refusal of a record delimiter that is neither name; it never repeats the value.</summary>
    private const string InvalidDelimiter = "InvalidRecordDelimiter: use LF or CRLF. Split on another byte with -RecordByte.";

    /// <summary>Refusal of a record byte that is not a whole number from 0 to 255.</summary>
    private const string InvalidByte = "InvalidRecordByte: use a whole number from 0 to 255.";

    /// <summary>Refusal of a byte that no text stream can be split on.</summary>
    private const string BytesModeRequired = "RecordByteRequiresBytesMode: a byte above 127 needs -StdOutEncoding Bytes and -StdErrEncoding Bytes.";

    /// <summary>Refusal of a call that both sets and lifts an output budget.</summary>
    private const string BudgetConflict = "NoBudgetConflict: -NoBudget lifts -MaxItems and -MaxOutputBytes. Set the budgets or lift them, not both.";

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
                ("CallbackMustBeScriptBlock: OnStdOut", ["-OnStdOut", "text", "exe"]),
                ("CallbackMustBeScriptBlock: OnStdErr", ["-OnStdErr", 1, "exe"]),
                ("CallbackMustBeScriptBlock: OnOutput", ["-OnOutput", null, "exe"]),
                ("CallbackMustBeScriptBlock: OnComplete", ["-OnComplete", "text", "exe"]),
                ("CallbackMustBeScriptBlock: OnOutput", ["-OnOutput", Array.Empty<object>(), "exe"]),
                ("CallbackMustBeScriptBlock: OnComplete", ["-OnComplete", new object[] { block, "text" }, "exe"]),
                ("CallbackMustBeScriptBlock: OnWatch", ["-Watch", ".", "-OnWatch", new object[] { block }, "exe"]),
                ("RecallReplayCannotExecute", ["-RecallId", "r", "-OnOutput", block, "exe"]),
                ("RecallReplayCannotExecute", ["-RecallId", "r", "-OnOutput", block, "-Mode", "Agent"]),
                ("RecallAnalysisCallbackRequired", ["-RecallId", "r"]),
                ("MissingExecutable", ["-AsObject"]),
                ("MissingExecutable", ["-AsObject:"]),
                ("UnexpectedArgumentsAfterArgumentList", ["-ArgumentList", new object[] { "a" }, "exe", "extra"]),
                ("QuietFactoryConflict: Data", ["-Data", 1, "-DataFactory", block, "exe"]),
                ("QuietFactoryMustBeScriptBlock: StateFactory", ["-StateFactory", "text", "exe"]),
                ("UnknownQuietOption: -Output", ["-Output", block, "exe"]),
                ("UnknownQuietOption: -StdOut", ["-StdOut", block, "exe"]),
                ("UnknownQuietOption: -StdErr", ["-StdErr", block, "exe"]),
                ("UnknownQuietOption: -Complete", ["-Complete", block, "exe"]),
                ("UnknownQuietOption: -WatchOnKeypress", ["-WatchOnKeypress", "exe"]),
                ("UnknownQuietOption: -StdoutMode", ["-StdoutMode", "Bytes", "exe"]),
                ("UnknownQuietOption: -StderrMode", ["-StderrMode", "Bytes", "exe"]),
                ("InvalidTransportOrStreamMode", ["-Encoding", "Text", "exe"]),
                ("InvalidTransportOrStreamMode", ["-Encoding", null, "exe"]),
                ("InvalidTransportOrStreamMode", ["-StdOutEncoding", "Text", "exe"]),
                ("InvalidTransportOrStreamMode", ["-StdErrEncoding", "", "exe"]),
                ("InvalidTransportOrStreamMode", ["-Encoding", "Text", "-StdOutEncoding", "Utf8", "-StdErrEncoding", "Utf8", "exe"]),
                ("WatchCannotCaptureRecall", ["-Timer", "1s", "-AsObject", "-SaveRecall", "exe"]),
                ("WatchCannotCaptureRecall", ["-KeyPress", "-AsObject", "-Recall", "exe"]),
                ("QuietScriptUnsupportedOption: RecallName", ["-Script", "s.ps1", "-RecallName", "n", "exe"]),
                ("QuietScriptUnsupportedOption: Zip", ["-Script", "s.ps1", "-Zip", "exe"]),
                ("QuietScriptUnsupportedOption: Compress", ["-Script", "s.ps1", "-Compress", "1", "exe"]),
                ("QuietScriptUnsupportedOption: AllowPartial", ["-Script", "s.ps1", "-AllowPartial", "exe"]),
                ("QuietScriptUnsupportedOption: CancellationToken", ["-Script", "s.ps1", "-CancellationToken", CancellationToken.None, "exe"]),
                ("QuietScriptUnsupportedOption: HandlerArguments", ["-Script", "s.ps1", "-HandlerArguments", new Hashtable(), "exe"]),
                ("WatchCannotCaptureRecall", ["-Watch", ".", "-AsObject", "-Recall", "exe"]),
                ("WatchRequired: OnWatch", ["-OnWatch", block, "exe"]),
                ("WatchRequired: WatchSkip", ["-WatchSkip", "a", "exe"]),
                ("WatchRequired: WatchSkipFromFile", ["-WatchSkipFromFile", "a", "exe"]),
                ("WatchRequired: WatchOnly", ["-WatchOnly", "a", "exe"]),
                ("WatchRequired: WatchOnlyFromFile", ["-WatchOnlyFromFile", "a", "exe"]),
                ("WatchRequired: WatchSettle", ["-WatchSettle", "1s", "exe"]),
                ("CallbackMustBeScriptBlock: OnWatch", ["-Watch", ".", "-OnWatch", "text", "exe"]),
                ("InvalidWatchPath", ["-Watch", "", "exe"]),
                ("InvalidWatchPath", ["-Watch", " ", "exe"]),
                ("InvalidWatchPath", ["-Watch", Array.Empty<object>(), "exe"]),
                ("InvalidWatchPath", ["-Watch", new object?[] { "a", null }, "exe"]),
                ("InvalidWatchPath", ["-Watch", TimeSpan.FromSeconds(1), "exe"]),
                ("InvalidWatchPath", ["-Watch", ".", "-WatchSkipFromFile", "", "exe"]),
                ("InvalidWatchPath", ["-Watch", ".", "-WatchOnlyFromFile", 5, "exe"]),
                ("QuietScriptUnsupportedOption: Watch", ["-Script", "s.ps1", "-Watch", ".", "exe"]),
                ("QuietScriptUnsupportedOption: Timer", ["-Script", "s.ps1", "-Timer", "1s", "exe"]),
                ("QuietScriptUnsupportedOption: KeyPress", ["-Script", "s.ps1", "-KeyPress", "exe"]),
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
                ("InputOptionsAreExclusive", ["-InputPath", "p", "-InputText", "a", "exe"]),
                ("InputOptionsAreExclusive", ["-Interaction", block, "-InputText", "a", "exe"]),
                ("InvalidSourceRole", ["-Role", "Bogus", "exe"]),
                ("InvalidLimits", ["-MaxItems", -1, "exe"]),
                (BudgetConflict, ["-NoBudget", "-MaxItems", 3, "exe"]),
                (BudgetConflict, ["-MaxOutputBytes", 300, "-nobudget", "exe"]),
                (BudgetConflict, ["-NoBudget:true", "-MaxItems", 3, "-MaxOutputBytes", 300, "exe"]),
                (BudgetConflict, ["-RecallId", "r", "-OnOutput", block, "-NoBudget", "-MaxItems", 3]),
                (BudgetConflict, ["-Script", "s.ps1", "-NoBudget", "-MaxOutputBytes", 300, "-OnOutput", block, "exe"]),
                ("EmptyExplicitContext", ["-C", " ", "exe"]),
                ("InvalidLogFile: name a file.", ["-LogFile", "", "exe"]),
                ("InvalidLogFile: name a file.", ["-LogFile", null, "exe"]),
                ("InvalidLogFile: name a file.", ["-LogFile", "logs/", "exe"]),
                ("InvalidLogFile: name a file.", ["-Script", "s.ps1", "-LogFile", " ", "-OnOutput", block, "exe"]),
                ("RecallReplayCannotExecute", ["-RecallId", "r", "-OnOutput", block, "-LogFile", "my.log"]),
                ("CallbackMustBeScriptBlock: Redact", ["-Redact", "text", "exe"]),
                ("CallbackMustBeScriptBlock: Redact", ["-Redact", null, "exe"]),
                ("RecallReplayCannotExecute", ["-RecallId", "r", "-OnOutput", block, "-Redact", block]),
                ("EmptyRecordDelimiter", ["-RecordDelimiter", "", "exe"]),
                ("EmptyRecordDelimiter", ["-RecordDelimiter", null, "exe"]),
                (InvalidDelimiter, ["-RecordDelimiter", "\n", "exe"]),
                (InvalidDelimiter, ["-RecordDelimiter", "\r\n", "exe"]),
                (InvalidDelimiter, ["-RecordDelimiter", ";", "exe"]),
                (InvalidDelimiter, ["-RecordDelimiter", "LF ", "exe"]),
                (InvalidDelimiter, ["-RecordDelimiter", "CRLFLF", "exe"]),
                ("RecordFramingConflict: use -RecordDelimiter or -RecordByte, not both.", ["-RecordDelimiter", "LF", "-RecordByte", 0, "exe"]),
                (InvalidByte, ["-RecordByte", 256, "exe"]),
                (InvalidByte, ["-RecordByte", -1, "exe"]),
                (InvalidByte, ["-RecordByte", 1.5, "exe"]),
                (InvalidByte, ["-RecordByte", "0x0A", "exe"]),
                (InvalidByte, ["-RecordByte", "", "exe"]),
                (InvalidByte, ["-RecordByte", null, "exe"]),
                (InvalidByte, ["-RecordByte", '\0', "exe"]),
                (InvalidByte, ["-RecallId", "r", "-OnOutput", block, "-RecordByte", 256]),
                (BytesModeRequired, ["-RecordByte", 128, "exe"]),
                (BytesModeRequired, ["-RecordByte", 128, "-StdOutEncoding", "Bytes", "exe"]),
                (BytesModeRequired, ["-RecordByte", 255, "-StdErrEncoding", "Bytes", "exe"]),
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
            foreach (string handler in new[] { "OnOutput", "OnStdOut", "OnStdErr", "OnComplete" })
                foreach (object value in new object[] { block, new object[] { block }, new object[] { block, block }, new List<ScriptBlock> { block, block, block } })
                    Require(ReferenceEquals(ReadQuietArgumentsCommand.Parse(["-" + handler, value, "exe"], directory, directory)[handler], value), "The handler value changed: " + handler);
            foreach (string interval in new[] { "x", "0s", "5m", "200", "-1s", "ms", "2147483648ms", "2147484s", " 1s" })
            {
                try { ReadQuietArgumentsCommand.Parse(["-Timer", interval, "exe"], directory, directory); throw new Exception("Accepted interval: " + interval); }
                catch (InvalidOperationException error) when (error.Message.StartsWith("InvalidTimerInterval: use a positive number", StringComparison.Ordinal)) { }
            }
            foreach (string settle in new[] { "x", "0ms", "5m", "200", "60001ms", "61s", "2147484s" })
            {
                try { ReadQuietArgumentsCommand.Parse(["-Watch", ".", "-WatchSettle", settle, "exe"], directory, directory); throw new Exception("Accepted quiet period: " + settle); }
                catch (InvalidOperationException error) when (error.Message.StartsWith("InvalidWatchSettle: use 1 ms to 60 s", StringComparison.Ordinal)) { }
            }
            return Task.CompletedTask;
        });

        await run("the facade parser reads the record delimiter by name and the record byte as a number", () =>
        {
            foreach (var (given, name) in new[] { ("LF", "LF"), ("lf", "LF"), ("Lf", "LF"), ("CRLF", "CRLF"), ("crlf", "CRLF") })
            {
                Hashtable lines = ReadQuietArgumentsCommand.Parse(["-AsObject", "-RecordDelimiter", given, "exe"], directory, directory);
                Require(lines["RecordDelimiter"] is string canonical && canonical == name && !lines.ContainsKey("RecordByte"), "Record delimiter " + given);
            }
            foreach (var (given, value) in new (object, int)[] { (0, 0), ((byte)10, 10), ("127", 127), (127L, 127), (PSObject.AsPSObject(9), 9) })
            {
                Hashtable split = ReadQuietArgumentsCommand.Parse(["-AsObject", "-RecordByte", given, "exe"], directory, directory);
                Require(split["RecordByte"] is int number && number == value && !split.ContainsKey("RecordDelimiter"), "Record byte " + given);
            }
            foreach (int high in new[] { 128, 255 })
                Require(ReadQuietArgumentsCommand.Parse(["-RecordByte", high, "-StdOutEncoding", "Bytes", "-StdErrEncoding", "Bytes", "exe"], directory, directory)["RecordByte"] is int kept && kept == high, "A byte above 127 was refused on byte streams");
            // A replay takes its stream modes from the capture, so the parser does not judge them.
            Hashtable replay = ReadQuietArgumentsCommand.Parse(["-RecallId", "r", "-OnOutput", block, "-RecordByte", 200], directory, directory);
            Require(((Hashtable)replay["ReplayOptions"]!)["RecordByte"] is 200, "A replay lost its record byte");
            // A saved script keeps the caller's spelling: it is read again when the script runs.
            Hashtable script = ReadQuietArgumentsCommand.Parse(["-Script", "s.ps1", "-RecordDelimiter", "crlf", "-OnOutput", block, "exe"], directory, directory);
            Require(Equals(script["RecordDelimiter"], "crlf"), "A script export changed the delimiter it was given");
            return Task.CompletedTask;
        });

        await run("the facade parser reads the log file as a full path from the caller's directory, whatever the tool's working directory", () =>
        {
            string caller = directory, elsewhere = Path.Combine(directory, "elsewhere");
            Hashtable relative = ReadQuietArgumentsCommand.Parse(["-LogFile", "logs/my.log", "-WorkingDirectory", elsewhere, "exe"], caller, elsewhere);
            Require(Equals(relative["LogFile"], Path.Combine(caller, "logs", "my.log")), "A relative log file: " + relative["LogFile"]);
            string absolute = Path.Combine(elsewhere, "my.log");
            Require(Equals(ReadQuietArgumentsCommand.Parse(["-logfile", PSObject.AsPSObject(absolute), "exe"], caller, caller)["LogFile"], absolute), "An absolute log file moved");
            Require(!ReadQuietArgumentsCommand.Parse(["-AsObject", "exe"], caller, caller).ContainsKey("LogFile"), "A call without a log file got one");
            // A saved script keeps the caller's spelling: the path is read again, from the caller's directory, when the script runs.
            Hashtable script = ReadQuietArgumentsCommand.Parse(["-Script", "s.ps1", "-LogFile", "logs/my.log", "-OnOutput", block, "exe"], caller, caller);
            Require(Equals(script["LogFile"], "logs/my.log"), "A script export changed the log file it was given: " + script["LogFile"]);
            return Task.CompletedTask;
        });

        await run("the facade parser frames a redacted call in lines unless the caller frames it, and keeps the callback", () =>
        {
            Hashtable lines = ReadQuietArgumentsCommand.Parse(["-AsObject", "-redact", block, "exe"], directory, directory);
            Require(ReferenceEquals(lines["Redact"], block) && Equals(lines["RecordDelimiter"], "LF") && !lines.ContainsKey("RecordByte"), "A redacted call without framing: " + lines["RecordDelimiter"]);
            Hashtable pairs = ReadQuietArgumentsCommand.Parse(["-Redact", PSObject.AsPSObject(block), "-RecordDelimiter", "crlf", "exe"], directory, directory);
            Require(Equals(pairs["RecordDelimiter"], "CRLF"), "A redacted call lost its delimiter: " + pairs["RecordDelimiter"]);
            Hashtable split = ReadQuietArgumentsCommand.Parse(["-Redact", block, "-RecordByte", 0, "exe"], directory, directory);
            Require(split["RecordByte"] is 0 && !split.ContainsKey("RecordDelimiter"), "A redacted call framed on a byte got lines as well");
            Require(!ReadQuietArgumentsCommand.Parse(["-AsObject", "-OnOutput", block, "exe"], directory, directory).ContainsKey("RecordDelimiter"), "A call without -Redact was framed");
            // A saved script keeps what the caller wrote: the default is applied again when the script runs.
            Hashtable script = ReadQuietArgumentsCommand.Parse(["-Script", "s.ps1", "-Redact", block, "-OnOutput", block, "exe"], directory, directory);
            Require(ReferenceEquals(script["Redact"], block) && !script.ContainsKey("RecordDelimiter"), "A script export framed the redacted call it saves");
            return Task.CompletedTask;
        });

        await run("the facade parser reads -NoBudget as a switch that keeps both budgets of the configuration and conflicts only with a written one", () =>
        {
            Hashtable lifted = ReadQuietArgumentsCommand.Parse(["-AsJson", "-nobudget", "exe"], directory, directory);
            Require(lifted["NoBudget"] is true && DeliveryCmdlet.LiftsBudget(lifted) && lifted.Keys.Cast<string>().Contains("NoBudget", StringComparer.Ordinal), "The switch was not read under its name");
            // The defaults still fill both budgets in: the delivery ignores them, and a reader of the request finds valid numbers.
            Require(Equals(lifted["MaxItems"], 20) && Equals(lifted["MaxOutputBytes"], 4096), "A lifted call lost the configured budgets: " + lifted["MaxItems"] + " " + lifted["MaxOutputBytes"]);
            Hashtable kept = ReadQuietArgumentsCommand.Parse(["-NoBudget:false", "-MaxItems", 3, "-MaxOutputBytes", 300, "exe"], directory, directory);
            Require(kept["NoBudget"] is false && !DeliveryCmdlet.LiftsBudget(kept) && Equals(kept["MaxItems"], 3) && Equals(kept["MaxOutputBytes"], 300), "A switch set to false lifted or refused a budget");
            Require(!DeliveryCmdlet.LiftsBudget(ReadQuietArgumentsCommand.Parse(["-AsJson", "exe"], directory, directory)), "A call without the switch lifted its budgets");
            Require(!DeliveryCmdlet.LiftsBudget(new Hashtable { ["NoBudget"] = null }) && DeliveryCmdlet.LiftsBudget(new Hashtable { ["NoBudget"] = PSObject.AsPSObject(true) }), "The switch value was not read as PowerShell reads a condition");
            // A replay delivers too, so it takes the switch and forwards nothing of it to the analysis.
            Hashtable replay = ReadQuietArgumentsCommand.Parse(["-RecallId", "r", "-OnOutput", block, "-NoBudget"], directory, directory);
            Require(replay["NoBudget"] is true && ((Hashtable)replay["ReplayOptions"]!).Count == 1, "A replay refused or forwarded the switch");
            Hashtable script = ReadQuietArgumentsCommand.Parse(["-Script", "s.ps1", "-NoBudget", "-OnOutput", block, "exe"], directory, directory);
            Require(script["NoBudget"] is true && !script.ContainsKey("MaxItems"), "A script export lost the switch or kept a default");
            return Task.CompletedTask;
        });

        await run("the facade parser reads watched paths as full paths, patterns as text and the quiet period as a time", () =>
        {
            string elsewhere = Path.Combine(directory, "elsewhere");
            Hashtable one = ReadQuietArgumentsCommand.Parse(["-AsObject", "-Watch", "sub", "exe"], elsewhere, directory);
            Require(one["Watch"] is string[] { Length: 1 } single && single[0] == Path.Combine(elsewhere, "sub"), "A relative watched path was not anchored to the current directory");
            Require(!one.ContainsKey("WatchSettle") && !one.ContainsKey("WatchSkip"), "An absent Watch option was invented");
            Hashtable several = ReadQuietArgumentsCommand.Parse(["-Watch", new object[] { "a", new PSObject(new DirectoryInfo(elsewhere)) }, "-OnWatch", block,
                "-WatchSkip", "*.tmp", "-WatchOnly", new object[] { "*.cs", "src/" }, "-WatchSkipFromFile", "skip.txt", "-WatchOnlyFromFile", new object[] { new FileInfo(Path.Combine(elsewhere, "only.txt")) },
                "-WatchSettle", "500ms", "exe"], elsewhere, directory);
            Require(several["Watch"] is string[] { Length: 2 } paths && paths[0] == Path.Combine(elsewhere, "a") && paths[1] == elsewhere, "Several watched paths changed");
            Require(several["WatchSkip"] is string[] { Length: 1 } skip && skip[0] == "*.tmp" && several["WatchOnly"] is string[] { Length: 2 } only && only[1] == "src/", "Inline patterns changed");
            Require(several["WatchSkipFromFile"] is string[] { Length: 1 } skipFiles && skipFiles[0] == Path.Combine(elsewhere, "skip.txt")
                && several["WatchOnlyFromFile"] is string[] { Length: 1 } onlyFiles && onlyFiles[0] == Path.Combine(elsewhere, "only.txt"), "A pattern file path was not made full");
            Require(several["WatchSettle"] is TimeSpan settle && settle == TimeSpan.FromMilliseconds(500) && ReferenceEquals(QuietRuntime.Unwrap(several["OnWatch"]), block), "The quiet period or the callback changed");
            foreach (var (text, milliseconds) in new[] { ("1ms", 1.0), ("60s", 60000.0), ("60000ms", 60000.0) })
                Require((TimeSpan)ReadQuietArgumentsCommand.Parse(["-Watch", ".", "-WatchSettle", text, "exe"], directory, directory)["WatchSettle"]! == TimeSpan.FromMilliseconds(milliseconds), "Quiet period " + text);
            // A watched path alone makes the call a repetition: on a console it gets the dashboard, as a timer does.
            var policy = (InvocationPolicy)ReadQuietArgumentsCommand.Parse(["-Watch", ".", "exe"], directory, directory, interactiveConsole: true)["InvocationPolicy"]!;
            Require(policy.UiMaxLines == 1, "A watched path did not make the call a repetition");
            return Task.CompletedTask;
        });

        await run("the facade parser reads intervals, switches, replay options, script exports, recall options and native forms", () =>
        {
            foreach (var (interval, milliseconds) in new[] { ("200ms", 200.0), ("2S", 2000.0), ("1s", 1000.0), ("2147483647ms", 2147483647.0), ("2147483s", 2147483000.0) })
                Require((TimeSpan)ReadQuietArgumentsCommand.Parse(["-AsObject", "-Timer", interval, "exe"], directory, directory)["Timer"]! == TimeSpan.FromMilliseconds(milliseconds), "Interval " + interval);

            Hashtable switches = ReadQuietArgumentsCommand.Parse(["-C", "ctx", "-AsObject:", false, "-AsJson:true", "-UI:false", "--", "-exe"], directory, directory);
            Require(switches["AsObject"] is false && switches["AsJson"] is true && switches["UI"] is false && Equals(switches["Context"], "ctx") && Equals(switches["FilePath"], "-exe"),
                "Switch forms: " + string.Join(",", switches.Keys.Cast<string>().Order()));

            Hashtable replay = ReadQuietArgumentsCommand.Parse(["-RecallId", "r", "-OnOutput", block, "-State", new Hashtable(), "-AsJson", "-RecallRoot", "root"], directory, directory);
            var forwarded = (Hashtable)replay["ReplayOptions"]!;
            Require(forwarded.Count == 2 && forwarded.ContainsKey("OnOutput") && forwarded.ContainsKey("State") && !replay.ContainsKey("InvocationPolicy"), "Replay options: " + string.Join(",", forwarded.Keys.Cast<string>()));

            Hashtable script = ReadQuietArgumentsCommand.Parse(["-Script", "s.ps1", "-Mode", "Agent", "exe", "a"], directory, directory);
            Require(Equals(script["Script"], "s.ps1") && !script.ContainsKey("TerminalSize") && !script.ContainsKey("InvocationPolicy"), "The script export kept the defaults");

            Hashtable defaults = ReadQuietArgumentsCommand.Parse(["-AsObject", "-Recall", "exe"], directory, directory);
            var options = (RecallOptions)defaults["RecallOptions"]!;
            Require(options.MaximumBytes == RecallOptions.DefaultMaximum, "Default recall size: " + options.MaximumBytes);
            Require(defaults["SuccessExitCodes"] is object[] { Length: 1 } codes && codes[0] is 0, "Exit code 0 is not the default success");
            Require(((Hashtable)ReadQuietArgumentsCommand.Parse(["-AsObject", "-Recall", "-RecallName", new string('n', 256), "exe"], directory, directory))["RecallName"] is string { Length: 256 }, "A 256-character name was refused");
            Require(ReadQuietArgumentsCommand.Parse(["-CollectEvents", "exe"], directory, directory)["CollectEvents"] is true, "The event switch was not read");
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
            var last = new PSObject("-last:");
            last.Properties.Add(new PSNoteProperty("<CommandParameterName>", "last"));
            Require(string.Join("|", (string[])ReadQuietArgumentsCommand.Parse(["exe", last], directory, directory)["ArgumentList"]!) == "-last:", "A final colon form looked past the arguments");
            Hashtable unsaved = ReadQuietArgumentsCommand.Parse(["-SaveRecall:false", "-Zip:false", "exe"], directory, directory);
            Require(unsaved["SaveRecall"] is false && unsaved["Zip"] is false, "A switch set to false was read as set");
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

        await run("the facade parser reads every value option by name, keeps each replay option and forwards only the analysis ones", () =>
        {
            Hashtable values = ReadQuietArgumentsCommand.Parse(["-drainTIMEOUTseconds", 2, "-handlerid", "h", "-projection", "p", "-terminalsize", new object[] { 100, 30 },
                "-readblockbytes", 8192, "-handlerarguments", new Hashtable(), "exe"], directory, directory);
            string[] keys = values.Keys.Cast<string>().ToArray();
            foreach (string name in new[] { "DrainTimeoutSeconds", "HandlerId", "Projection", "TerminalSize", "ReadBlockBytes", "HandlerArguments" })
                Require(keys.Contains(name, StringComparer.Ordinal), "A value option lost its canonical name: " + name);
            Require(Equals(values["DrainTimeoutSeconds"], 2) && Equals(values["HandlerId"], "h") && Equals(values["Projection"], "p") && Equals(values["ReadBlockBytes"], 8192)
                && values["HandlerArguments"] is Hashtable && values["TerminalSize"] is object[] { Length: 2 }, "A value option changed its value");
            // The colon form matches across a line break, so its value is still the following argument.
            Require(Equals(ReadQuietArgumentsCommand.Parse(["-Context:a\nb", "ctx", "exe"], directory, directory)["Context"], "ctx"), "A colon form spanning lines was not read");

            Hashtable yaml = ReadQuietArgumentsCommand.Parse(["-RecallId", "r", "-AsYaml", "-OnStdOut", block, "-OnStdErr", block, "-OnComplete", block, "-Data", 1, "-Encoding", "Utf16", "-StdOutEncoding", "Utf8",
                "-StdErrEncoding", "Bytes", "-RecordDelimiter", "LF", "-MaxRecordBytes", 64, "-Projection", "p", "-AllowPartial", "-MaxItems", 3, "-MaxOutputBytes", 100000, "-Tokenizer", "off"], directory, directory);
            var forwarded = new HashSet<string>(((Hashtable)yaml["ReplayOptions"]!).Keys.Cast<string>(), StringComparer.Ordinal);
            Require(forwarded.SetEquals(["OnStdOut", "OnStdErr", "OnComplete", "Data", "Encoding", "StdOutEncoding", "StdErrEncoding", "RecordDelimiter", "MaxRecordBytes", "Projection", "AllowPartial"]),
                "Forwarded replay options: " + string.Join(",", forwarded.Order(StringComparer.Ordinal)));
            Hashtable objects = ReadQuietArgumentsCommand.Parse(["-RecallId", "r", "-AsObject", "-OnComplete", block], directory, directory);
            Require(objects["AsObject"] is true && ((Hashtable)objects["ReplayOptions"]!).Count == 1, "An object replay was refused or forwarded its format");
            return Task.CompletedTask;
        });

        await run("property: the encoding of one stream wins over -Encoding, which wins over the configuration, and the request keeps the exact names", () =>
        {
            string?[] names = [null, "Utf8", "utf16", "BYTES"];
            string Exact(string? own, string? both) => (own ?? both)?.ToUpperInvariant() switch { null or "UTF8" => "Utf8", "UTF16" => "Utf16", _ => "Bytes" };
            foreach (string? both in names)
                foreach (string? stdout in names)
                    foreach (string? stderr in names)
                    {
                        var arguments = new List<object?>();
                        foreach (var (option, value) in new[] { ("-StdErrEncoding", stderr), ("-Encoding", both), ("-StdOutEncoding", stdout) }) if (value is not null) arguments.AddRange([option, value]);
                        Hashtable request = ReadQuietArgumentsCommand.Parse([.. arguments, "exe"], directory, directory);
                        Require(Equals(request["StdOutEncoding"], Exact(stdout, both)) && Equals(request["StdErrEncoding"], Exact(stderr, both)) && !request.ContainsKey("Encoding"),
                            string.Join(" ", arguments) + ": " + request["StdOutEncoding"] + "/" + request["StdErrEncoding"]);
                    }
            var random = new Random(20261229);
            for (int index = 0; index < 200; index++)
            {
                string name = new([.. Enumerable.Range(0, random.Next(0, 8)).Select(_ => "Utf816Bytes -_"[random.Next(14)])]);
                if (new[] { "utf8", "utf16", "bytes" }.Contains(name.ToLowerInvariant())) continue;
                string code = "";
                try { ReadQuietArgumentsCommand.Parse(["-Encoding", name, "exe"], directory, directory); } catch (InvalidOperationException error) { code = error.Message; }
                Require(code == "InvalidTransportOrStreamMode", "Encoding accepted: [" + name + "] " + code);
            }
            return Task.CompletedTask;
        });
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
