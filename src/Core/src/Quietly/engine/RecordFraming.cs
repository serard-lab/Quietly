using System.Collections;
using System.Globalization;
using System.Text;

namespace Quietly;

/// <summary>The two ways a call cuts a stream into records: by line ending (<c>RecordDelimiter</c>) or on one byte (<c>RecordByte</c>).</summary>
internal static class RecordFraming
{
    /// <summary>A line feed ends a record; a carriage return directly before it belongs to the terminator.</summary>
    internal const string Lf = "LF";
    /// <summary>Only a carriage return directly followed by a line feed ends a record.</summary>
    internal const string CrLf = "CRLF";

    /// <summary>Reads a record delimiter as one of its two names, whatever their case.</summary>
    /// <param name="value">Caller text.</param>
    /// <exception cref="InvalidOperationException">EmptyRecordDelimiter for an empty text; InvalidRecordDelimiter for any other one, which is never echoed.</exception>
    internal static string DelimiterName(string value)
    {
        if (value.Length == 0) throw new InvalidOperationException("EmptyRecordDelimiter");
        if (string.Equals(value, Lf, StringComparison.OrdinalIgnoreCase)) return Lf;
        if (string.Equals(value, CrLf, StringComparison.OrdinalIgnoreCase)) return CrLf;
        throw new InvalidOperationException("InvalidRecordDelimiter: use LF or CRLF. Split on another byte with -RecordByte.");
    }

    /// <summary>Reads a record byte as a whole number from 0 to 255.</summary>
    /// <param name="value">Unwrapped caller value: a number or its decimal text.</param>
    /// <exception cref="InvalidOperationException">InvalidRecordByte.</exception>
    internal static int ByteValue(object? value) =>
        int.TryParse(InvariantText.Of(value), NumberStyles.None, CultureInfo.InvariantCulture, out int number) && number <= 255
            ? number
            : throw new InvalidOperationException("InvalidRecordByte: use a whole number from 0 to 255.");

    /// <summary>Refuses a byte that cannot be one character of a text stream.</summary>
    /// <param name="value">Validated record byte.</param>
    /// <param name="stdoutEncoding">Exact name of the stdout encoding.</param>
    /// <param name="stderrEncoding">Exact name of the stderr encoding.</param>
    /// <exception cref="InvalidOperationException">RecordByteRequiresBytesMode.</exception>
    internal static void RequireBytesMode(int value, string stdoutEncoding, string stderrEncoding)
    {
        if (value > 127 && (stdoutEncoding != StreamEncodings.Bytes || stderrEncoding != StreamEncodings.Bytes))
            throw new InvalidOperationException("RecordByteRequiresBytesMode: a byte above 127 needs -StdOutEncoding Bytes and -StdErrEncoding Bytes.");
    }

    /// <summary>Characters a capture stores for a named delimiter.</summary>
    /// <param name="name">LF or CRLF.</param>
    internal static string Characters(string name) => name == Lf ? "\n" : "\r\n";

    /// <summary>Name of the delimiter a capture stored, or null when it is neither line ending.</summary>
    /// <param name="characters">Stored characters.</param>
    internal static string? NameOf(string characters) => characters switch { "\n" => Lf, "\r\n" => CrLf, _ => null };

    /// <summary>True when the request cuts its streams into records.</summary>
    /// <param name="request">Validated options.</param>
    internal static bool Requested(Hashtable request) => request.ContainsKey("RecordDelimiter") || request.ContainsKey("RecordByte") || LinesByDefault(request);

    /// <summary>True when a stream callback is set without a framing option: text is then cut as with <see cref="Lf"/>, live and in a replay.</summary>
    /// <param name="request">Validated options.</param>
    private static bool LinesByDefault(Hashtable request) => request.ContainsKey("OnStdOut") || request.ContainsKey("OnStdErr");

    /// <summary>Record byte of a request, or null.</summary>
    /// <param name="request">Validated options.</param>
    internal static int? ByteOf(Hashtable request) => request.ContainsKey("RecordByte") ? ByteValue(Cmdlets.QuietRuntime.Unwrap(request["RecordByte"])) : null;

    /// <summary>Canonical delimiter name of a request, or null.</summary>
    /// <param name="request">Validated options.</param>
    internal static string? NameOf(Hashtable request) => request.ContainsKey("RecordDelimiter") ? DelimiterName(InvariantText.Of(Cmdlets.QuietRuntime.Unwrap(request["RecordDelimiter"]))) : null;

    /// <summary>Builds the decoder and framer of one text stream.</summary>
    /// <param name="request">Validated options.</param>
    /// <param name="maximum">Maximum record bytes.</param>
    /// <param name="encoding">Strict encoding of the stream.</param>
    internal static TextStreamState TextState(Hashtable request, int maximum, Encoding encoding)
    {
        if (ByteOf(request) is { } value) return new TextStreamState(TextFraming.Character, maximum, (char)value, encoding);
        return new TextStreamState((NameOf(request) ?? (LinesByDefault(request) ? Lf : null)) switch { null => TextFraming.Chunks, Lf => TextFraming.Lf, _ => TextFraming.CrLf }, maximum, encoding: encoding);
    }
}
