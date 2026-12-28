using System.Collections;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Language;

namespace Quietly.Cmdlets;

internal enum InvocationDelivery { Object, Json, Yaml }

/// <summary>Resolves presentation and delivery once, independently of native execution.</summary>
internal sealed record InvocationPolicy(string Mode, int? UiMaxLines, InvocationDelivery Delivery)
{
    private static readonly Dictionary<string, (string Mode, bool Ui, InvocationDelivery Delivery)> Defaults = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Agent"] = ("Agent", false, InvocationDelivery.Json),
        ["User"] = ("User", true, InvocationDelivery.Yaml),
        ["Script"] = ("Script", false, InvocationDelivery.Object),
    };

    /// <summary>Returns the parsed facade policy or resolves an internal request as a script call.</summary>
    internal static InvocationPolicy ForRequest(Hashtable request) =>
        request["InvocationPolicy"] as InvocationPolicy ?? Resolve(request, false);

    /// <summary>True when the caller requested repetition by timer, by key or by file-system change.</summary>
    /// <param name="request">Facade options.</param>
    internal static bool IsWatch(Hashtable request) => request.ContainsKey("Timer") || Flag(request, "KeyPress") || request.ContainsKey("Watch");

    /// <summary>Validates explicit overrides and supplies the defaults for the selected mode.</summary>
    /// <param name="request">Validated facade options.</param>
    /// <param name="interactivePrompt">Called directly from the console prompt.</param>
    /// <param name="interactiveConsole">Console attached even when the call is made from a script.</param>
    internal static InvocationPolicy Resolve(Hashtable request, bool interactivePrompt, bool interactiveConsole = false)
    {
        string mode = request.ContainsKey("Mode")
            ? LanguagePrimitives.ConvertTo<string>(request["Mode"])
            : interactivePrompt ? "User" : "Script";
        if (!Defaults.TryGetValue(mode, out var defaults)) throw new InvalidOperationException("InvalidQuietMode");

        InvocationDelivery? explicitDelivery = ExplicitDelivery(request);
        InvocationDelivery delivery = explicitDelivery ?? defaults.Delivery;
        if (defaults.Mode == "Agent" && delivery == InvocationDelivery.Object)
            throw new InvalidOperationException("AgentModeRequiresJsonOrYaml");

        bool watching = IsWatch(request);
        bool ui = request.ContainsKey("UI") ? Flag(request, "UI")
            : defaults.Ui || (watching && interactiveConsole && !request.ContainsKey("Mode"));
        if (watching && explicitDelivery is not null)
        {
            if (Flag(request, "UI")) throw new InvalidOperationException("WatchUiAndOutputFormatAreExclusive");
            ui = false;
        }
        if (request.ContainsKey("MaxLines") && !ui) throw new InvalidOperationException("MaxLinesRequiresUI");
        int? maxLines = null;
        if (ui)
        {
            maxLines = request.ContainsKey("MaxLines")
                ? Convert.ToInt32(QuietRuntime.Unwrap(request["MaxLines"]), CultureInfo.InvariantCulture) : 1;
            if (maxLines <= 0) throw new InvalidOperationException("MaxLinesMustBePositive");
        }
        return new(defaults.Mode, maxLines, delivery);
    }

    /// <summary>Reads a selected format, rejecting simultaneous truthy switches.</summary>
    internal static InvocationDelivery? ExplicitDelivery(Hashtable request)
    {
        bool asObject = Flag(request, "AsObject"), asJson = Flag(request, "AsJson"), asYaml = Flag(request, "AsYaml");
        if ((asObject && (asJson || asYaml)) || (asJson && asYaml)) throw new InvalidOperationException("OutputFormatsAreExclusive");
        if (asObject) return InvocationDelivery.Object;
        if (asJson) return InvocationDelivery.Json;
        return asYaml ? InvocationDelivery.Yaml : null;
    }

    private static bool Flag(Hashtable request, string name) => LanguagePrimitives.IsTrue(request[name]);
}

/// <summary>Converts native arguments consistently for display, reusable definitions and launch.</summary>
internal static class NativeCommandLine
{
    /// <summary>Converts the exact vector, preserving empty arguments and order.</summary>
    internal static string[] Arguments(object? value) => QuietRuntime.Unwrap(value) switch
    {
        null => [],
        string[] strings => strings,
        string single => [single],
        IEnumerable items => items.Cast<object?>().Select(Text).ToArray(),
        { } single => [Text(single)],
    };

    /// <summary>Formats the original executable token and its arguments for inspection.</summary>
    /// <param name="request">Parsed live request: the parser refuses one without an executable, and a replay has none to display.</param>
    internal static string Display(Hashtable request) =>
        string.Join(" ", Arguments(request["ArgumentList"]).Prepend(Text(request["FilePath"])).Select(Quote));

    private static string Text(object? value) => InvariantText.Of(QuietRuntime.Unwrap(value));

    private static string Quote(string value) =>
        value.Length > 0 && value.All(character => char.IsLetterOrDigit(character) || "_./:\\-".Contains(character))
            ? value : "'" + CodeGeneration.EscapeSingleQuotedStringContent(value) + "'";
}
