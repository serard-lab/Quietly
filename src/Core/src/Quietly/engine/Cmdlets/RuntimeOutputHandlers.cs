using System.Diagnostics;
using System.Management.Automation;

namespace Quietly.Cmdlets;

/// <summary>Output handlers of one invocation: the registered blocks that rewrite each record before anything else reads it.</summary>
public sealed partial class QuietRuntime
{
    /// <summary>Output handlers selected for this call, in the order they run.</summary>
    internal OutputHandlerStage[] OutputStages { get; set; } = [];

    /// <summary>Identities of the output handlers that rewrite the records of this call, in the order they run; empty when none reads it.</summary>
    public string[] OutputHandlers => [.. OutputStages.Select(stage => stage.Id)];

    /// <summary>Runs the output handlers of this call on one record of stdout or stderr, each on what the one before it produced.</summary>
    /// <typeparam name="T">Text of a text record, or the bytes of a byte record.</typeparam>
    /// <param name="stream">Native stream name.</param>
    /// <param name="record">Record as Core framed it; replaced by what the handlers produced, masked.</param>
    /// <returns>False when a handler failed: the record reaches nothing.</returns>
    private bool Rewrite<T>(string stream, ref T record) where T : class
    {
        string? name = stream switch { "stdout" => "StdOut", "stderr" => "StdErr", _ => null };
        PSObject? original = null;
        foreach (OutputHandlerStage stage in OutputStages)
        {
            if (name is null || !stage.Definition.ContainsKey(name)) continue;
            PSObject evt = RecordEvent(stream, record);
            // Its own object: a handler that changes the event it receives leaves the original as Core framed it.
            original ??= RecordEvent(stream, record);
            evt.Properties.Add(new PSNoteProperty("Original", original));
            evt.Properties.Add(new PSNoteProperty("State", stage.State));
            string? failure = null;
            var watch = Stopwatch.StartNew();
            try
            {
                object? value = Callback(stage.Definition[name], [evt, this], false).Value;
                // What a handler produces is masked before the next one, the -Redact callbacks and every sink read it.
                if (value is T next) record = Masked(next);
                else if (value is not null) failure = "OutputHandlerMustReturnOneRecord";
            }
            // A handler reads what a redaction has not masked yet in another form: its message could quote it.
            catch (Exception error) { failure = Redaction is null ? error.Message : RedactFailure(error); }
            finally { CallbackMs += watch.Elapsed.TotalMilliseconds; }
            if (failure is null) continue;
            AnalysisComplete = false;
            AddError("OutputHandlerFailed", "Output", stage.Id + ": " + failure);
            return false;
        }
        return true;
    }

    /// <summary>Builds the event of one framed record, as -OnOutput receives it.</summary>
    private static PSObject RecordEvent<T>(string stream, T record) where T : class =>
        record is string text ? NewEvent(stream, "Text", null, text, null) : NewEvent(stream, "Bytes", (byte[])(object)record, null, ((byte[])(object)record).Length);

    /// <summary>Masks the registered values in a record a handler produced, and counts the markers; the record itself outside a redaction.</summary>
    private T Masked<T>(T record) where T : class
    {
        if (Redaction is not { } scope) return record;
        long before = scope.Registry.Replacements;
        object masked = record is string text ? scope.Registry.Mask(text) : scope.Registry.Mask((byte[])(object)record);
        markers += scope.Registry.Replacements - before;
        return (T)masked;
    }
}
