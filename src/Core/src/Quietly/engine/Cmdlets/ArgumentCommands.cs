using System.Collections;
using System.Globalization;
using System.Management.Automation;
using System.Text.RegularExpressions;

namespace Quietly.Cmdlets;

/// <summary>Separates exact facade options from the uninterpreted native argument vector; internal to the module.</summary>
[Cmdlet(VerbsCommunications.Read, "QuietArguments")]
[OutputType(typeof(Hashtable))]
public sealed class ReadQuietArgumentsCommand : QuietCmdlet
{
    // The option lists are properties, not static fields: mutation testing runs every case against a mutant of a static
    // initializer, and only the parser cases against these. The compiler caches one array per constant list, so a read
    // allocates nothing. Keep "new string[]": a mutated element is no constant, and "[...]" would then not compile.

    /// <summary>Boolean facade switches; a trailing colon form carries an explicit value.</summary>
    internal static ReadOnlySpan<string> Switches => new string[] { "AsObject", "AsJson", "AsYaml", "Recall", "SaveRecall", "Zip", "AllowPartial", "UI", "CollectEvents", "MeasurePhases", "KeyPress", "NoBudget" };

    /// <summary>Facade options that consume the following argument.</summary>
    internal static ReadOnlySpan<string> Values => new string[]
    {
        "Mode", "OnOutput", "OnStdOut", "OnStdErr", "OnComplete", "Listeners", "Context", "Data", "State", "WorkingDirectory", "TimeoutSeconds", "DrainTimeoutSeconds", "Environment", "Transport",
        "Encoding", "StdOutEncoding", "StdErrEncoding", "InputText", "InputBytes", "InputPath", "Interaction", "RecordDelimiter", "RecordByte", "MaxRecordBytes", "MaxOutputBytes",
        "MaxItems", "Role", "HandlerId", "CancellationFile", "CancellationToken", "Projection", "Tokenizer", "FilePath", "ArgumentList", "TerminalSize",
        "SuccessExitCodes", "ReadBlockBytes", "RecallMaxBytes", "RecallPolicy", "RecallId", "RecallName", "RecallRoot", "Compress", "Script",
        "DataFactory", "StateFactory", "HandlerArguments", "MaxLines", "Timer", "LogFile", "Redact",
        "Watch", "OnWatch", "WatchSkip", "WatchSkipFromFile", "WatchOnly", "WatchOnlyFromFile", "WatchSettle",
    };

    /// <summary>Event handler options; each takes one block or several.</summary>
    private static ReadOnlySpan<string> Handlers => new string[] { "OnOutput", "OnStdOut", "OnStdErr", "OnComplete" };

    /// <summary>True for an event handler option, in any case.</summary>
    /// <param name="name">Option name without its dash.</param>
    internal static bool IsHandler(string name) => Canonical(Handlers, name) is not null;

    /// <summary>Options that only mean something with -Watch.</summary>
    private static ReadOnlySpan<string> WatchDependent => new string[] { "OnWatch", "WatchSkip", "WatchSkipFromFile", "WatchOnly", "WatchOnlyFromFile", "WatchSettle" };

    /// <summary>Longest quiet period of -WatchSettle.</summary>
    private static TimeSpan LongestSettle => TimeSpan.FromSeconds(60);

    /// <summary>Options a saved-capture replay may combine with its identifier.</summary>
    private static ReadOnlySpan<string> ReplayAllowed => new string[]
    {
        "RecallId", "RecallRoot", "AsObject", "AsJson", "AsYaml", "OnOutput", "OnStdOut", "OnStdErr", "OnComplete", "Data", "State", "Encoding", "StdOutEncoding", "StdErrEncoding",
        "RecordDelimiter", "RecordByte", "MaxRecordBytes", "Projection", "AllowPartial", "MaxItems", "MaxOutputBytes", "Tokenizer", "NoBudget",
    };

    /// <summary>Options forwarded to the offline replay.</summary>
    private static ReadOnlySpan<string> ReplayForwarded =>
        new string[] { "OnOutput", "OnStdOut", "OnStdErr", "OnComplete", "Data", "State", "Encoding", "StdOutEncoding", "StdErrEncoding", "RecordDelimiter", "RecordByte", "MaxRecordBytes", "Projection", "AllowPartial" };

    /// <summary>Matches the colon form of a switch such as -AsObject:$false.</summary>
    private static readonly Regex Colon = new("^([^:]+):(.*)$", RegexOptions.Compiled | RegexOptions.Singleline);

    /// <summary>Original arguments received by Invoke-Quietly.</summary>
    [Parameter(Position = 0)]
    public object?[] Arguments { get; set; } = [];

    /// <summary>True when the facade is called directly from an interactive terminal prompt.</summary>
    [Parameter]
    public SwitchParameter InteractivePrompt { get; set; }

    /// <inheritdoc />
    protected override void EndProcessing()
    {
        try
        {
            bool topLevel = QuietCallState.Depth == 0;
            WriteObject(Parse(Arguments ?? [], CurrentDirectory, SessionState.Path.CurrentLocation.Path,
                InteractivePrompt && topLevel, InteractiveConsole(topLevel, Host.Name, Console.IsInputRedirected, Console.IsOutputRedirected)));
        }
        catch (Exception error) when (error is not PipelineStoppedException) { FailWith(error); }
    }

    /// <summary>True when a top-level call runs in the console host with neither standard stream redirected.</summary>
    /// <param name="topLevel">The call is not nested in another quiet call.</param>
    /// <param name="hostName">Name of the PowerShell host.</param>
    /// <param name="inputRedirected">Standard input is redirected.</param>
    /// <param name="outputRedirected">Standard output is redirected.</param>
    internal static bool InteractiveConsole(bool topLevel, string hostName, bool inputRedirected, bool outputRedirected) =>
        topLevel && hostName == "ConsoleHost" && !inputRedirected && !outputRedirected;

    /// <summary>Case-insensitive membership, matching PowerShell -in.</summary>
    private static string? Canonical(ReadOnlySpan<string> names, string name)
    {
        foreach (string known in names) if (string.Equals(known, name, StringComparison.OrdinalIgnoreCase)) return known;
        return null;
    }

    /// <summary>Converts with PowerShell string-cast semantics, where null becomes the empty string.</summary>
    private static string Text(object? value) => LanguagePrimitives.ConvertTo<string>(value);

    /// <summary>Parses, validates and completes the request.</summary>
    internal static Hashtable Parse(object?[] args, string currentDirectory, string location,
        bool interactivePrompt = false, bool interactiveConsole = false)
    {
        var request = new Hashtable(StringComparer.OrdinalIgnoreCase);
        // A queue, not an index: each turn of a loop takes an argument or throws on an empty queue, so no mutant can make the
        // loop endless. A bounded test fails on an endless loop but cannot stop it, and it goes on filling the test host.
        var remaining = new Queue<object?>(args);
        while (remaining.Count > 0)
        {
            // Read before the test, so a mutated condition never leaves the argument unassigned.
            var argument = QuietRuntime.Unwrap(remaining.Peek()) as string;
            if (argument is null || !argument.StartsWith('-') || argument == "--") break;
            string name = Text(remaining.Dequeue()).TrimStart('-');
            bool switchValue = true;
            Match match = Colon.Match(name);
            if (match.Success)
            {
                name = match.Groups[1].Value;
            }
            if (string.Equals(name, "C", StringComparison.OrdinalIgnoreCase)) name = "Context";
            if (Canonical(Switches, name) is { } flag)
            {
                if (match.Success)
                {
                    string suffix = match.Groups[2].Value;
                    if (suffix.Length > 0) switchValue = bool.Parse(suffix);
                    else if (remaining.Count > 0) switchValue = LanguagePrimitives.IsTrue(remaining.Dequeue());
                }
                request[flag] = switchValue; continue;
            }
            if (Canonical(Values, name) is not { } option) throw new InvalidOperationException("UnknownQuietOption: " + argument);
            if (remaining.Count == 0) throw new InvalidOperationException("MissingQuietOptionValue: " + option);
            request[option] = remaining.Dequeue();
        }
        if (remaining.Count > 0 && QuietRuntime.Unwrap(remaining.Peek()) is string separator && separator == "--") remaining.Dequeue();
        foreach (string callback in Handlers)
        {
            if (!request.ContainsKey(callback)) continue;
            try { _ = QuietRuntime.NormalizeHandlers(request[callback]); }
            catch (InvalidOperationException error) { throw new InvalidOperationException(error.Message + ": " + callback); }
        }
        foreach (string callback in new[] { "OnWatch", "Redact" })
            if (request.ContainsKey(callback) && QuietRuntime.Unwrap(request[callback]) is not ScriptBlock)
                throw new InvalidOperationException("CallbackMustBeScriptBlock: " + callback);
        if (request.ContainsKey("RecallId"))
        {
            if (remaining.Count > 0 || request.Keys.Cast<string>().Any(key => Canonical(ReplayAllowed, key) is null)) throw new InvalidOperationException("RecallReplayCannotExecute");
            if (!QuietRuntime.HasAnalysisCallback(request)) throw new InvalidOperationException("RecallAnalysisCallbackRequired");
            var replay = new Hashtable(StringComparer.OrdinalIgnoreCase);
            foreach (string key in ReplayForwarded) if (request.ContainsKey(key)) replay[key] = request[key];
            request["ReplayOptions"] = replay;
        }
        else if (!request.ContainsKey("FilePath"))
        {
            if (remaining.Count == 0) throw new InvalidOperationException("MissingExecutable");
            request["FilePath"] = Text(remaining.Dequeue());
        }
        if (!request.ContainsKey("ArgumentList")) request["ArgumentList"] = ReadNativeArguments(remaining);
        else
        {
            if (remaining.Count > 0) throw new InvalidOperationException("UnexpectedArgumentsAfterArgumentList");
            request["ArgumentList"] = NativeCommandLine.Arguments(request["ArgumentList"]);
        }
        foreach (string name in new[] { "Data", "State" })
        {
            string factory = name + "Factory";
            if (!request.ContainsKey(factory)) continue;
            if (request.ContainsKey(name)) throw new InvalidOperationException("QuietFactoryConflict: " + name);
            if (QuietRuntime.Unwrap(request[factory]) is not ScriptBlock) throw new InvalidOperationException("QuietFactoryMustBeScriptBlock: " + factory);
        }
        bool saving = Flag(request, "SaveRecall");
        if (InvocationPolicy.IsWatch(request))
            if (saving || Flag(request, "Recall")) throw new InvalidOperationException("WatchCannotCaptureRecall");
        if (request.ContainsKey("Timer"))
            request["Timer"] = ParseWatchInterval(Text(request["Timer"]), "InvalidTimerInterval: use a positive number of milliseconds (200ms) or seconds (1s).");
        foreach (string option in WatchDependent)
            if (request.ContainsKey(option) && !request.ContainsKey("Watch")) throw new InvalidOperationException("WatchRequired: " + option);
        foreach (string option in new[] { "Watch", "WatchSkipFromFile", "WatchOnlyFromFile" })
            if (request.ContainsKey(option)) request[option] = WatchPaths(request[option], currentDirectory);
        foreach (string option in new[] { "WatchSkip", "WatchOnly" })
            if (request.ContainsKey(option)) request[option] = NativeCommandLine.Arguments(request[option]);
        if (request.ContainsKey("WatchSettle"))
        {
            const string invalid = "InvalidWatchSettle: use 1 ms to 60 s, as milliseconds (500ms) or seconds (1s).";
            TimeSpan settle = ParseWatchInterval(Text(request["WatchSettle"]), invalid);
            if (settle > LongestSettle) throw new InvalidOperationException(invalid);
            request["WatchSettle"] = settle;
        }
        Hashtable? exportRequest = null;
        if (request.ContainsKey("Script"))
        {
            foreach (string key in request.Keys)
                if (key.Contains("Recall", StringComparison.OrdinalIgnoreCase) || key.Contains("Watch", StringComparison.OrdinalIgnoreCase) || Canonical(["Zip", "Compress", "AllowPartial", "CancellationToken", "HandlerArguments", "Timer", "KeyPress"], key) is not null)
                    throw new InvalidOperationException("QuietScriptUnsupportedOption: " + key);
            exportRequest = (Hashtable)request.Clone();
        }
        // Read before the defaults fill both budgets in: only a budget the caller wrote conflicts with lifting them.
        if (DeliveryCmdlet.LiftsBudget(request) && (request.ContainsKey("MaxItems") || request.ContainsKey("MaxOutputBytes"))) throw new InvalidOperationException(DeliveryCmdlet.NoBudgetConflict);
        IDictionary configuration = ConfigurationService.Snapshot(currentDirectory).Values;
                var defaults = new Hashtable
        {
            ["WorkingDirectory"] = location, ["TimeoutSeconds"] = configuration["execution.timeoutSeconds"], ["DrainTimeoutSeconds"] = configuration["execution.drainTimeoutSeconds"],
            ["Environment"] = new Hashtable(), ["Transport"] = configuration["streams.transport"], ["MaxRecordBytes"] = configuration["streams.maxRecordBytes"],
            ["MaxOutputBytes"] = configuration["delivery.maxOutputBytes"], ["MaxItems"] = configuration["delivery.maxItems"], ["Role"] = "Business",
            ["Tokenizer"] = configuration["tokenization.tokenizer"], ["TerminalSize"] = new object[] { 120, 40 }, ["SuccessExitCodes"] = new object[] { 0 },
            ["ReadBlockBytes"] = configuration["streams.readBlockBytes"],
        };
        foreach (DictionaryEntry entry in defaults) if (!request.ContainsKey(entry.Key)) request[entry.Key] = entry.Value;
        // -Encoding names both streams, and the option of one stream wins over it.
        bool shared = request.ContainsKey("Encoding");
        foreach (var (option, setting) in new[] { ("StdOutEncoding", "streams.stdoutEncoding"), ("StdErrEncoding", "streams.stderrEncoding") })
            if (!request.ContainsKey(option)) request[option] = shared ? request["Encoding"] : configuration[setting];
        if (request.ContainsKey("RecallId")) _ = InvocationPolicy.ExplicitDelivery(request);
        else request["InvocationPolicy"] = InvocationPolicy.Resolve(request, interactivePrompt && exportRequest is null, interactiveConsole);
        if (request.ContainsKey("AllowPartial") && !request.ContainsKey("RecallId")) throw new InvalidOperationException("AllowPartialRequiresReplay");
        if (saving && !Flag(request, "AsObject")) throw new InvalidOperationException("SaveRecallRequiresExplicitAsObject");
        if (request.ContainsKey("RecallName"))
        {
            string recallName = Text(request["RecallName"]);
            if ((!saving && !Flag(request, "Recall")) || string.IsNullOrWhiteSpace(recallName) || recallName.Length > 256) throw new InvalidOperationException("InvalidRecallName");
        }
        if (request.ContainsKey("RecallRoot") && !saving && !request.ContainsKey("RecallId")) throw new InvalidOperationException("RecallRootRequiresSaveOrReplay");
        if (Flag(request, "Zip") && !saving) throw new InvalidOperationException("ZipRequiresSaveRecall");
        if (request.ContainsKey("Compress"))
        {
            if (!Flag(request, "Zip") || !TryParseCompression(Text(request["Compress"]), out int level))
                throw new InvalidOperationException("InvalidRecallCompression");
            request["Compress"] = level;
        }
        if (Flag(request, "Recall") || request.ContainsKey("RecallMaxBytes") || request.ContainsKey("RecallPolicy"))
        {
            if (!Flag(request, "Recall") || !Flag(request, "AsObject")) throw new InvalidOperationException("RecallRequiresExplicitAsObject");
            string size = request.ContainsKey("RecallMaxBytes") ? Text(request["RecallMaxBytes"]) : Text(configuration["recall.maxBytes"]);
            string policy = request.ContainsKey("RecallPolicy") ? Text(request["RecallPolicy"]) : Text(configuration["recall.policy"]);
            request["RecallOptions"] = new RecallOptions(size, policy);
        }
        if (new[] { "InputText", "InputBytes", "InputPath", "Interaction" }.Count(request.ContainsKey) > 1) throw new InvalidOperationException("InputOptionsAreExclusive");
        string? limitError = FacadeOptionValidator.FirstError(
            Text(request["Tokenizer"]), Text(request["Transport"]), [Text(request[shared ? "Encoding" : "StdOutEncoding"]), Text(request["StdOutEncoding"]), Text(request["StdErrEncoding"])], Text(request["Role"]),
            Number(request["TimeoutSeconds"]), Number(request["MaxRecordBytes"]), Number(request["MaxOutputBytes"]), Number(request["MaxItems"]),
            Number(request["DrainTimeoutSeconds"]), Number(request["ReadBlockBytes"]), LanguagePrimitives.ConvertTo<double[]>(request["TerminalSize"]));
        if (!string.IsNullOrEmpty(limitError)) throw new InvalidOperationException(limitError);
        // The request keeps one exact name per stream, so nothing later compares case or looks for -Encoding.
        foreach (string option in new[] { "StdOutEncoding", "StdErrEncoding" }) request[option] = StreamEncodings.Canonical(Text(request[option]));
        request.Remove("Encoding");
        request["WorkingDirectory"] = Path.GetFullPath(Text(request["WorkingDirectory"]), currentDirectory);
        if (request.ContainsKey("Context") && string.IsNullOrWhiteSpace(Text(request["Context"]))) throw new InvalidOperationException("EmptyExplicitContext");
        // A relative log starts from the caller's location, like the options above, not from the tool's working directory.
        if (request.ContainsKey("LogFile")) request["LogFile"] = RecordLog.Resolve(Text(request["LogFile"]), currentDirectory);
        // A redaction callback reads records: lines, unless the caller frames the output otherwise.
        if (request.ContainsKey("Redact") && !request.ContainsKey("RecordDelimiter") && !request.ContainsKey("RecordByte")) request["RecordDelimiter"] = "LF";
        if (request.ContainsKey("RecordDelimiter"))
        {
            if (request.ContainsKey("RecordByte")) throw new InvalidOperationException("RecordFramingConflict: use -RecordDelimiter or -RecordByte, not both.");
            request["RecordDelimiter"] = RecordFraming.DelimiterName(Text(request["RecordDelimiter"]));
        }
        else if (request.ContainsKey("RecordByte"))
        {
            int recordByte = RecordFraming.ByteValue(QuietRuntime.Unwrap(request["RecordByte"]));
            // A replay takes its stream modes from the capture, which the replay checks itself.
            if (!request.ContainsKey("RecallId")) RecordFraming.RequireBytesMode(recordByte, Text(request["StdOutEncoding"]), Text(request["StdErrEncoding"]));
            request["RecordByte"] = recordByte;
        }
        return exportRequest ?? request;
    }

    /// <summary>Collects the verbatim native argument vector that follows the executable.</summary>
    /// <param name="remaining">Arguments not read yet, the first native one in front; emptied.</param>
    private static string[] ReadNativeArguments(Queue<object?> remaining)
    {
        var native = new List<string>();
        while (remaining.Count > 0)
        {
            object? raw = remaining.Dequeue();
            object? argument = QuietRuntime.Unwrap(raw);
            if (argument is ScriptBlock or IDictionary) throw new InvalidOperationException("QuietOptionsMustPrecedeExecutable");
            if (argument is string text && text.EndsWith(':') && raw is PSObject wrapped && wrapped.Properties["<CommandParameterName>"] is not null && remaining.Count > 0)
            {
                native.Add(text + Text(remaining.Dequeue()));
                continue;
            }
            if (argument is IEnumerable sequence && argument is not string)
            {
                foreach (object? value in sequence) if (value is not null) native.Add(Text(value));
            }
            else if (argument is not null) native.Add(Text(argument));
        }
        return native.ToArray();
    }

    /// <summary>Parses a ZIP compression level; only the integers 0 through 9 are valid.</summary>
    /// <param name="text">Invariant-culture integer text.</param>
    /// <param name="level">Parsed level when valid.</param>
    public static bool TryParseCompression(string text, out int level) =>
        int.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out level) && level >= 0 && level <= 9;

    /// <summary>Reads the paths of -Watch or of a pattern-file option as full paths.</summary>
    /// <param name="value">One path or several, as text or as file-system items.</param>
    /// <param name="currentDirectory">Directory that anchors relative paths.</param>
    /// <exception cref="InvalidOperationException">InvalidWatchPath for no path, an empty one, or a value that is not a path.</exception>
    internal static string[] WatchPaths(object? value, string currentDirectory)
    {
        object? unwrapped = QuietRuntime.Unwrap(value);
        IEnumerable<object?> items = unwrapped is IEnumerable sequence and not string ? sequence.Cast<object?>() : [unwrapped];
        string[] paths = items.Select(item => QuietRuntime.Unwrap(item) switch
        {
            string text when !string.IsNullOrWhiteSpace(text) => Path.GetFullPath(text, currentDirectory),
            FileSystemInfo entry => entry.FullName,
            _ => throw new InvalidOperationException("InvalidWatchPath"),
        }).ToArray();
        return paths.Length > 0 ? paths : throw new InvalidOperationException("InvalidWatchPath");
    }

    /// <summary>Reads a positive whole number with an explicit ms or s suffix.</summary>
    /// <param name="text">Invariant-culture interval, such as 200ms or 1s.</param>
    /// <param name="invalid">Code and advice raised for any other text.</param>
    private static TimeSpan ParseWatchInterval(string text, string invalid)
    {
        int unit = text.EndsWith("ms", StringComparison.OrdinalIgnoreCase) ? 1
            : text.EndsWith("s", StringComparison.OrdinalIgnoreCase) ? 1000 : 0;
        int suffixLength = unit == 1 ? 2 : 1;
        if (unit == 0 || !int.TryParse(text.AsSpan(0, text.Length - suffixLength), NumberStyles.None, CultureInfo.InvariantCulture, out int amount)
            || amount < 1 || amount > int.MaxValue / unit)
            throw new InvalidOperationException(invalid);
        return TimeSpan.FromMilliseconds(amount * unit);
    }

    /// <summary>True when the switch is present and truthy.</summary>
    private static bool Flag(Hashtable request, string key) => request.ContainsKey(key) && LanguagePrimitives.IsTrue(request[key]);

    /// <summary>Converts with PowerShell [double] semantics.</summary>
    private static double Number(object? value) => LanguagePrimitives.ConvertTo<double>(value);
}
