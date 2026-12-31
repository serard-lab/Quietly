using System.Collections;
using System.Management.Automation;

namespace Quietly.Cmdlets;

/// <summary>A call configured over several statements: one property per facade option, then <see cref="Start"/>.</summary>
public static class CallMethods
{
    private static readonly PSCodeMethod StartMethod = new(nameof(Start), typeof(CallMethods).GetMethod(nameof(Start))!);

    /// <summary>Creates a call on which no option is set.</summary>
    /// <remarks>The parser owns the option names, so a new option appears here without a second list.</remarks>
    internal static PSObject Create()
    {
        var call = new PSObject();
        call.TypeNames.Insert(0, "Quietly.Call");
        foreach (string option in ReadQuietArgumentsCommand.Switches) call.Properties.Add(new PSNoteProperty(option, null));
        foreach (string option in ReadQuietArgumentsCommand.Values) call.Properties.Add(new PSNoteProperty(option, HoldsBlocks(option) ? new List<ScriptBlock>() : null));
        call.Methods.Add(StartMethod);
        return call;
    }

    /// <summary>Runs the configured call through the facade and returns what it returns, once it ends.</summary>
    /// <remarks>Every default and every refusal stays the facade's own, so both forms of a call behave the same.</remarks>
    /// <param name="call">The configured call. It is not changed, so it can start again.</param>
    public static object? Start(PSObject call)
    {
        ScriptBlock invoke = ScriptBlock.Create("param($quietArguments) " + QuietSession.ModuleName + "\\Invoke-Quietly @quietArguments");
        return invoke.InvokeReturnAsIs([Arguments(call)]);
    }

    /// <summary>Writes the options that are set as facade arguments; null, or a handler list without a block, means not set.</summary>
    /// <param name="call">The configured call.</param>
    internal static object?[] Arguments(PSObject call)
    {
        var arguments = new List<object?>();
        foreach (string option in ReadQuietArgumentsCommand.Switches)
            if (call.Properties[option]?.Value is { } flag) arguments.Add("-" + option + ":" + LanguagePrimitives.IsTrue(flag));
        foreach (string option in ReadQuietArgumentsCommand.Values)
        {
            // No pattern variable here: a mutant that leaves it unassigned makes Stryker drop every mutant of the method.
            object? value = call.Properties[option]?.Value;
            if (value is null || HoldsBlocks(option) && QuietRuntime.Unwrap(value) is ICollection { Count: 0 }) continue;
            arguments.Add("-" + option);
            arguments.Add(value);
        }
        return arguments.ToArray();
    }

    /// <summary>True for an option that takes several blocks, whose property starts as an empty list.</summary>
    private static bool HoldsBlocks(string option) => option == "Listeners" || ReadQuietArgumentsCommand.IsHandler(option);
}

/// <summary>Creates a call to configure over several statements and to run with Start().</summary>
[Cmdlet(VerbsCommon.New, "QuietCall")]
[OutputType("Quietly.Call")]
public sealed class NewQuietCallCommand : PSCmdlet
{
    /// <inheritdoc />
    protected override void EndProcessing() => WriteObject(CallMethods.Create());
}
