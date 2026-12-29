using System.Collections;
using System.Collections.Specialized;
using System.Diagnostics;
using System.Management.Automation;
using System.Text;

namespace Quietly.Cmdlets;

/// <summary>Redaction shared by every call of one call tree: the values, the callbacks that register more, and the records they read.</summary>
internal sealed class RedactionScope
{
    /// <summary>Values registered so far, by any call of the tree.</summary>
    internal RedactionRegistry Registry { get; } = new();

    /// <summary>Callbacks of the calls that passed -Redact and are still running, the outermost first, each with the runtime it receives.</summary>
    internal List<(object? Callback, QuietRuntime Owner)> Callbacks { get; } = [];

    /// <summary>Command lines and records handed to a callback.</summary>
    internal long Records { get; set; }
}

/// <summary>Redaction of one invocation: masking of the native bytes, the callback on each record, and what the result reports.</summary>
public sealed partial class QuietRuntime
{
    /// <summary>Redaction of the call tree this call belongs to; null when no call of the tree passed -Redact.</summary>
    internal RedactionScope? Redaction { get; set; }

    /// <summary>Masking state of each native stream of this call.</summary>
    private readonly Dictionary<string, RedactionStream> maskedStreams = new(StringComparer.Ordinal);

    /// <summary>Registers a value that nothing of this call tree shows from now on. Callbacks, companions, the log, errors and deliveries receive <c>[REDACTED:label]</c> in its place.</summary>
    /// <param name="value">Text to hide, matched exactly. A line break in it is matched as LF and as CRLF.</param>
    /// <param name="label">Name shown in place of the value: 1 to 64 letters, digits, underscores, dots or hyphens.</param>
    /// <exception cref="InvalidOperationException">RedactUnavailable when no call of the tree passed -Redact, or InvalidRedactionLabel, InvalidRedactionValue, RedactionLimitExceeded.</exception>
    public void Redact(string value, string label)
    {
        if (Redaction is not { } scope) throw new RedactionException("RedactUnavailable: pass -Redact to the call.");
        scope.Registry.Add(value, label);
    }

    /// <summary>Joins the redaction of the enclosing call, or starts one when this call passes -Redact. The callback of this call is added when the call runs.</summary>
    /// <param name="parent">Enclosing runtime, if any.</param>
    internal void JoinRedaction(QuietRuntime? parent)
    {
        Redaction = parent?.Redaction;
        if (Request.ContainsKey("Redact")) Redaction ??= new RedactionScope();
    }

    /// <summary>Withdraws the callback of this call at its end; the values it registered stay for the rest of the tree.</summary>
    internal void LeaveRedaction() => Redaction?.Callbacks.RemoveAll(entry => ReferenceEquals(entry.Owner, this));

    /// <summary>Adds the callback of this call to the redaction of its call tree and gives it the command line, before anything runs.</summary>
    /// <returns>False when the callback failed: nothing may start.</returns>
    internal bool RedactCommand()
    {
        if (Redaction is not { } scope || !Request.ContainsKey("Redact")) return true;
        scope.Callbacks.Add((Request["Redact"], this));
        // A replay knows a command line only when its capture saved one.
        if (argv is not { } line) return true;
        scope.Records++;
        byte[] bytes = Encoding.UTF8.GetBytes(line);
        return RunRedact(Request["Redact"], this, NewEvent("command", "Text", bytes, line, bytes.Length));
    }

    /// <summary>Masks the registered values in one native block, before anything else reads it.</summary>
    /// <param name="scope">Redaction of the call tree.</param>
    /// <param name="stream">Native stream name.</param>
    /// <param name="block">Bytes as the tool wrote them.</param>
    /// <returns>Masked bytes; fewer than the block when its end could be the start of a value.</returns>
    private byte[] MaskBlock(RedactionScope scope, string stream, byte[] block)
    {
        if (!maskedStreams.TryGetValue(stream, out RedactionStream? state)) state = maskedStreams[stream] = new RedactionStream(scope.Registry, EncodingName(stream) == StreamEncodings.Utf16);
        return state.Push(block);
    }

    /// <summary>Hands to the analysis what the masking held back at the end of each stream.</summary>
    private void FinishMasking()
    {
        foreach ((string stream, RedactionStream state) in maskedStreams)
        {
            byte[] rest = state.Finish();
            if (rest.Length > 0) Analyze(stream, rest);
        }
    }

    /// <summary>Runs the callbacks of the call tree on one text record, then masks it.</summary>
    /// <param name="scope">Redaction of the call tree.</param>
    /// <param name="stream">Native stream name.</param>
    /// <param name="text">Record; replaced by its masked form.</param>
    /// <returns>False when a callback failed: the record reaches nothing.</returns>
    private bool RedactText(RedactionScope scope, string stream, ref string text)
    {
        scope.Records++;
        // A later callback reads the record as the earlier ones left it.
        foreach ((object? callback, QuietRuntime owner) in scope.Callbacks.ToArray())
        {
            byte[] bytes = Encoding.UTF8.GetBytes(text);
            if (!RunRedact(callback, owner, NewEvent(stream, "Text", bytes, text, bytes.Length))) return false;
            text = scope.Registry.Mask(text);
        }
        return true;
    }

    /// <summary>Runs the callbacks of the call tree on one byte record, then masks it.</summary>
    /// <param name="scope">Redaction of the call tree.</param>
    /// <param name="stream">Native stream name.</param>
    /// <param name="record">Record; replaced by its masked form.</param>
    /// <returns>False when a callback failed: the record reaches nothing.</returns>
    private bool RedactBytes(RedactionScope scope, string stream, ref byte[] record)
    {
        scope.Records++;
        foreach ((object? callback, QuietRuntime owner) in scope.Callbacks.ToArray())
        {
            string? text;
            try { text = StrictUtf8.Instance.GetString(record); }
            catch (DecoderFallbackException) { text = null; }
            if (!RunRedact(callback, owner, NewEvent(stream, "Bytes", record, text, record.Length))) return false;
            record = scope.Registry.Mask(record);
        }
        return true;
    }

    /// <summary>Invokes one redaction callback and fails the analysis closed when it throws or emits anything.</summary>
    private bool RunRedact(object? callback, QuietRuntime owner, PSObject evt)
    {
        var watch = Stopwatch.StartNew();
        try
        {
            Callback(callback, [evt, owner], true);
            return true;
        }
        catch (Exception error)
        {
            AnalysisComplete = false;
            AddError("RedactCallbackFailed", "Redact", RedactFailure(error));
            return false;
        }
        finally { CallbackMs += watch.Elapsed.TotalMilliseconds; }
    }

    /// <summary>Describes a failed redaction callback without its message, which could quote the record it was reading.</summary>
    /// <param name="error">Failure of the callback.</param>
    internal static string RedactFailure(Exception error)
    {
        for (Exception? current = error; current is not null; current = current.InnerException)
            if (current is RedactionException refusal) return refusal.Message;
        if (error is InvalidOperationException { Message: "CallbackUnexpectedOutput" or "CallbackMustBeScriptBlock" }) return error.Message;
        int line = error is RuntimeException { ErrorRecord.InvocationInfo: { } position } ? position.ScriptLineNumber : 0;
        return error.GetType().Name + (line > 0 ? " at script line " + line.ToString(System.Globalization.CultureInfo.InvariantCulture) : "") + "; its message is withheld.";
    }

    /// <summary>Masks the registered values in every diagnostic of this call, whenever they were registered.</summary>
    internal void MaskErrors()
    {
        if (Redaction is not { } scope) return;
        foreach (object error in Errors)
            if (error is Hashtable fields && fields["Message"] is string message) fields["Message"] = scope.Registry.Mask(message, false);
    }

    /// <summary>What the redaction of the call tree did so far: counts and labels, never a value.</summary>
    internal object? RedactionReport()
    {
        if (Redaction is not { } scope) return null;
        var labels = new OrderedDictionary();
        foreach (KeyValuePair<string, long> label in scope.Registry.Labels) labels[label.Key] = label.Value;
        var report = new PSObject();
        report.Properties.Add(new PSNoteProperty("Records", scope.Records));
        report.Properties.Add(new PSNoteProperty("Replacements", scope.Registry.Replacements));
        report.Properties.Add(new PSNoteProperty("Labels", labels.AsReadOnly()));
        return report;
    }
}
