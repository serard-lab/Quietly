using System.Collections;
using System.Collections.Specialized;
using System.Management.Automation;

namespace Quietly.Cmdlets;

/// <summary>One output handler selected for a call, with the state its blocks share during that call.</summary>
/// <param name="Id">Identity the handler was registered under.</param>
/// <param name="Definition">Registered definition: its StdOut and StdErr blocks.</param>
/// <param name="State">State of this handler for this call, empty at the first record.</param>
internal sealed record OutputHandlerStage(string Id, Hashtable Definition, Hashtable State);

/// <summary>Session-wide registry of output handlers: blocks that rewrite the records of one binary before anything else reads them.</summary>
public static class OutputHandlerRegistry
{
    /// <summary>Registered output handlers in registration order, by identity. A call runs them in that order.</summary>
    public static readonly OrderedDictionary Handlers = new(StringComparer.Ordinal);

    /// <summary>True while the handlers of a call are being selected: a probe that selection runs is read as the tool wrote it.</summary>
    [ThreadStatic]
    private static bool selecting;

    /// <summary>Stores a validated copy of one definition.</summary>
    /// <param name="id">Stable identity, such as <c>git.v1</c>.</param>
    /// <param name="definition">Binary, the optional version policy and Match, and the StdOut and StdErr blocks.</param>
    internal static void Register(string id, Hashtable definition)
    {
        if (!definition.ContainsKey("StdOut") && !definition.ContainsKey("StdErr")) throw new InvalidOperationException("MissingOutputHandlerField: StdOut or StdErr");
        if (definition.ContainsKey("TestVersion") && !definition.ContainsKey("Probe") && !definition.ContainsKey("ProbeFactory"))
            throw new InvalidOperationException("MissingOutputHandlerField: Probe or ProbeFactory");
        if (Handlers.Contains(id)) throw new InvalidOperationException("OutputHandlerAlreadyRegistered: " + id);
        var copy = (Hashtable)definition.Clone();
        copy["Id"] = id;
        Handlers[id] = copy;
    }

    /// <summary>Selects the output handlers of one call that runs a tool: those of its binary whose Match and version policy accept it.</summary>
    /// <param name="runtime">Call about to start its tool, with a resolved FilePath.</param>
    /// <returns>The selected handlers in registration order; none for a call made while another selection probes a version.</returns>
    internal static OutputHandlerStage[] Select(QuietRuntime runtime)
    {
        if (selecting) return [];
        selecting = true;
        try
        {
            var stages = new List<OutputHandlerStage>();
            string filePath = HandlerRegistry.Text(runtime.Request["FilePath"]);
            string binary = HandlerRegistry.BinaryOf(filePath);
            foreach (Hashtable handler in Handlers.Values.Cast<Hashtable>().ToArray())
            {
                if (HandlerRegistry.Text(handler["Binary"]) != binary) continue;
                if (handler.ContainsKey("Match") && !HandlerRegistry.OneBoolean(HandlerRegistry.Block(handler["Match"]).Invoke(runtime.Request, runtime), "OutputHandlerMatchMustReturnOneBoolean")) continue;
                string id = HandlerRegistry.Text(handler["Id"]);
                if (handler.ContainsKey("TestVersion"))
                {
                    // An output handler and a handler of the same name keep separate versions: their probes need not agree.
                    string key = ProbeIdentity.Build("output:" + id, filePath, (IDictionary)QuietRuntime.Unwrap(runtime.Request["Environment"])!);
                    // A registration with TestVersion has a probe, so there is always a version to read.
                    _ = HandlerRegistry.TryVersion(handler, key, runtime, out object? version);
                    if (!HandlerRegistry.OneBoolean(HandlerRegistry.Block(handler["TestVersion"]).Invoke(version), "VersionPredicateMustReturnOneBoolean")) continue;
                }
                stages.Add(new OutputHandlerStage(id, handler, new Hashtable(StringComparer.Ordinal)));
            }
            return [.. stages];
        }
        finally { selecting = false; }
    }
}

/// <summary>Registers an output handler: blocks that rewrite each record of one binary before the redaction, the log, the capture and the callbacks read it. Import never launches a binary.</summary>
[Cmdlet(VerbsLifecycle.Register, "QuietOutputHandler")]
public sealed class RegisterQuietOutputHandlerCommand : QuietCmdlet
{
    /// <summary>Definition fields a caller binds as parameters.</summary>
    private static readonly string[] Fields = ["Binary", "VersionRange", "TestVersion", "Probe", "ProbeFactory", "Match", "StdOut", "StdErr"];

    /// <summary>Stable identity, such as <c>git.v1</c>.</summary>
    [Parameter(Mandatory = true, Position = 0)]
    [Alias("Id")]
    public string Handler { get; set; } = null!;

    /// <summary>Executable name the handler reads, without extension: <c>git</c>.</summary>
    [Parameter(Mandatory = true)]
    [ValidateNotNullOrEmpty]
    public string Binary { get; set; } = null!;

    /// <summary>Versions the handler was written for, as text for <c>Get-QuietOutputHandler</c>. TestVersion decides.</summary>
    [Parameter]
    public string? VersionRange { get; set; }

    /// <summary>Says whether the handler reads a version: receives what the probe returned and returns one Boolean. Without it the handler reads every version and nothing is probed.</summary>
    [Parameter]
    public ScriptBlock? TestVersion { get; set; }

    /// <summary>Returns the version of the tool: receives the runtime and returns one value. Run once per binary identity.</summary>
    [Parameter]
    public ScriptBlock? Probe { get; set; }

    /// <summary>Returns the command Core runs to read the version, as a handler ProbeFactory does: Arguments and Options.</summary>
    [Parameter]
    public ScriptBlock? ProbeFactory { get; set; }

    /// <summary>Says whether the handler reads a call, before any probe: receives the request and the runtime and returns one Boolean.</summary>
    [Parameter]
    public ScriptBlock? Match { get; set; }

    /// <summary>Rewrites one record of stdout: receives the event and the runtime, returns the new record or nothing to leave it.</summary>
    [Parameter]
    public ScriptBlock? StdOut { get; set; }

    /// <summary>Rewrites one record of stderr: receives the event and the runtime, returns the new record or nothing to leave it.</summary>
    [Parameter]
    public ScriptBlock? StdErr { get; set; }

    /// <inheritdoc />
    protected override void EndProcessing()
    {
        var definition = new Hashtable(StringComparer.Ordinal);
        foreach (string field in Fields)
            if (MyInvocation.BoundParameters.TryGetValue(field, out object? value) && value is not null) definition[field] = value;
        try { OutputHandlerRegistry.Register(Handler, definition); }
        catch (Exception error) when (error is not PipelineStoppedException) { FailWith(error); }
    }
}

/// <summary>Removes one output handler of the session without process or filesystem changes.</summary>
[Cmdlet(VerbsLifecycle.Unregister, "QuietOutputHandler")]
public sealed class UnregisterQuietOutputHandlerCommand : QuietCmdlet
{
    /// <summary>Registered identity.</summary>
    [Parameter(Mandatory = true, Position = 0)]
    [Alias("Id")]
    public string Handler { get; set; } = null!;

    /// <inheritdoc />
    protected override void EndProcessing() => OutputHandlerRegistry.Handlers.Remove(Handler);
}

/// <summary>Lists the registered output handlers in the order a call runs them, without probing a binary.</summary>
[Cmdlet(VerbsCommon.Get, "QuietOutputHandler")]
[OutputType(typeof(PSObject))]
public sealed class GetQuietOutputHandlerCommand : QuietCmdlet
{
    /// <summary>Optional executable name.</summary>
    [Parameter(Position = 0)]
    public string? Binary { get; set; }

    /// <inheritdoc />
    protected override void EndProcessing()
    {
        foreach (Hashtable handler in OutputHandlerRegistry.Handlers.Values.Cast<Hashtable>().ToArray())
        {
            if (!string.IsNullOrEmpty(Binary) && !Equals(handler["Binary"], Binary)) continue;
            var view = new PSObject();
            foreach (string name in new[] { "Id", "Binary", "VersionRange" }) view.Properties.Add(new PSNoteProperty(name, handler[name]));
            view.Properties.Add(new PSNoteProperty("Streams", new[] { "StdOut", "StdErr" }.Where(handler.ContainsKey).ToArray()));
            WriteObject(view);
        }
    }
}
