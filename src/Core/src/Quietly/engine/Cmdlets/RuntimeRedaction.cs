using System.Buffers;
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

    /// <summary>True when this call belongs to a redacted call tree: Core masks what it reads before a callback or a handler receives it.</summary>
    public bool IsRedacted => Redaction is not null;

    /// <summary>Masking state of each native stream of this call.</summary>
    private readonly Dictionary<string, RedactionStream> maskedStreams = new(StringComparer.Ordinal);

    /// <summary>Redacted output of the block being analysed, kept for the captures of this call until the block ends or another stream speaks.</summary>
    private readonly ArrayBufferWriter<byte> kept = new();

    /// <summary>Stream of the kept output; null until something is kept.</summary>
    private string? keptStream;

    /// <summary>Markers written in the output of this call, the command line and the diagnostics left out.</summary>
    private long markers;

    /// <summary>Markers written in the output of this call; null outside a redaction.</summary>
    internal long? Redactions => Redaction is null ? null : markers;

    /// <summary>True once the analysis reached the end of the streams without a failure: every record was handed on.</summary>
    internal bool StreamsAnalyzed { get; private set; }

    /// <summary>Whether the captures of this call hold all the output that was read: always for raw output, and for redacted output unless a failed analysis withheld some.</summary>
    internal bool CaptureComplete => Redaction is null || StreamsAnalyzed;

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
        // A replay knows a command line only when its capture saved one. A call inside a redaction hands its
        // command line as the tree left it: its callback reads no value that another call registered.
        if (ArgvString is not { } line) return true;
        scope.Records++;
        byte[] bytes = Encoding.UTF8.GetBytes(line);
        return RunRedact(Request["Redact"], this, NewEvent("command", "Text", bytes, line, bytes.Length));
    }

    /// <summary>Lets the dashboard of a redacted call draw, once its command line was read: every line it shows is masked with the values registered by then and later.</summary>
    internal void RevealUi()
    {
        if (Redaction is { } scope) Ui?.Redact(scope.Registry.Display);
    }

    /// <summary>Masks the registered values in one native block, before anything else reads it.</summary>
    /// <param name="scope">Redaction of the call tree.</param>
    /// <param name="stream">Native stream name.</param>
    /// <param name="block">Bytes as the tool wrote them.</param>
    /// <returns>Masked bytes; fewer than the block when its end could be the start of a value.</returns>
    private byte[] MaskBlock(RedactionScope scope, string stream, byte[] block)
    {
        if (!maskedStreams.TryGetValue(stream, out RedactionStream? state)) state = maskedStreams[stream] = new RedactionStream(scope.Registry, EncodingName(stream) == StreamEncodings.Utf16);
        long before = scope.Registry.Replacements;
        byte[] masked = state.Push(block);
        markers += scope.Registry.Replacements - before;
        return masked;
    }

    /// <summary>Hands to the analysis what the masking held back at the end of each stream.</summary>
    private void FinishMasking()
    {
        foreach ((string stream, RedactionStream state) in maskedStreams)
        {
            // Only a call inside a redaction masks a stream.
            long before = Redaction!.Registry.Replacements;
            byte[] rest = state.Finish();
            markers += Redaction.Registry.Replacements - before;
            if (rest.Length > 0) Analyze(stream, rest);
        }
    }

    /// <summary>Keeps redacted text of one stream for the captures of this call, in the encoding a replay decodes it from.</summary>
    /// <param name="stream">Native stream name.</param>
    /// <param name="text">Redacted record, or the terminator the tool wrote after it.</param>
    private void Keep(string stream, string text)
    {
        if (KeepFor(stream)) StreamEncodings.Text(EncodingName(stream))!.GetBytes(text, kept);
    }

    /// <summary>Keeps redacted bytes of one stream for the captures of this call.</summary>
    /// <param name="stream">Native stream name.</param>
    /// <param name="bytes">Masked block, redacted record, or the record byte after it.</param>
    private void Keep(string stream, ReadOnlySpan<byte> bytes)
    {
        if (KeepFor(stream)) kept.Write(bytes);
    }

    /// <summary>Starts keeping for a stream: what another stream kept goes to the captures first, so each event stays the output of one stream, in order.</summary>
    /// <returns>False when this call captures nothing.</returns>
    private bool KeepFor(string stream)
    {
        // Stryker disable once Statement,Boolean : without a capture the kept bytes go nowhere; leaving here only spares copying them.
        if (RecallWriter is null && RecallCollector is null) return false;
        if (keptStream != stream) FlushKept();
        keptStream = stream;
        return true;
    }

    /// <summary>Appends the kept output to the captures of this call as one event.</summary>
    private void FlushKept()
    {
        if (kept.WrittenCount == 0) return;
        byte[] bytes = kept.WrittenSpan.ToArray();
        kept.ResetWrittenCount();
        Retain(keptStream!, bytes);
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
            long before = scope.Registry.Replacements;
            text = scope.Registry.Mask(text);
            markers += scope.Registry.Replacements - before;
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
            long before = scope.Registry.Replacements;
            record = scope.Registry.Mask(record);
            markers += scope.Registry.Replacements - before;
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
        int line = error is RuntimeException script && script.ErrorRecord.InvocationInfo is { } position ? position.ScriptLineNumber : 0;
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
