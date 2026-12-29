using System.Text;

namespace Quietly;

/// <summary>Caller-local strict text decoding and delimiter framing, without IPC or callbacks.</summary>
public sealed class TextStreamState : IDisposable
{
    /// <summary>Incremental strict decoder for exactly one native stream.</summary>
    private readonly Decoder decoder;
    /// <summary>Optional exact UTF-16 delimiter.</summary>
    private readonly string? delimiter;
    /// <summary>Maximum UTF-8 bytes in a record or unfinished fragment.</summary>
    private readonly int maximum;
    /// <summary>Maximum extra bytes temporarily needed to recognize a delimiter.</summary>
    private readonly long delimiterBytes;
    /// <summary>Only the current unfinished record, never the complete native document.</summary>
    private StringBuilder pending = new();
    /// <summary>UTF-8 replacement-compatible byte count of the unfinished record.</summary>
    private long pendingBytes;
    /// <summary>Whether the last pending UTF-16 character is a high surrogate.</summary>
    private bool highSurrogate;
    /// <summary>Rejects reuse after completion or disposal.</summary>
    private bool finished;

    /// <summary>Creates state without retaining any native input.</summary>
    /// <param name="delimiter">Null for chunk text, otherwise the exact record delimiter.</param>
    /// <param name="maximum">Maximum UTF-8 record bytes, excluding a complete delimiter, whatever the native encoding.</param>
    /// <param name="encoding">Strict encoding of the native stream; UTF-8 when null.</param>
    public TextStreamState(string? delimiter, int maximum, Encoding? encoding = null)
    {
        if (maximum < 1 || delimiter?.Length == 0) throw new ArgumentOutOfRangeException(nameof(maximum));
        this.delimiter = delimiter; this.maximum = maximum;
        decoder = (encoding ?? StrictUtf8.Instance).GetDecoder();
        if (delimiter != null) delimiterBytes = Encoding.UTF8.GetByteCount(delimiter);
    }

    /// <summary>Decodes one transient block; incomplete code points remain in the strict decoder.</summary>
    /// <param name="bytes">One native block, not retained.</param>
    public string Decode(byte[] bytes)
    {
        ObjectDisposedException.ThrowIf(finished, this);
        var characters = new char[bytes.Length + 2];
        int count = decoder.GetChars(bytes, 0, bytes.Length, characters, 0, false);
        return new string(characters, 0, count);
    }

    /// <summary>Yields each complete record lazily, retaining only its unfinished suffix.</summary>
    /// <param name="text">Decoded chunk; caller still owns callback dispatch.</param>
    public IEnumerable<string> Frame(string text)
    {
        ObjectDisposedException.ThrowIf(finished, this);
        if (delimiter == null) throw new InvalidOperationException("RecordDelimiterMissing");
        foreach (char character in text)
        {
            pending.Append(character);
            pendingBytes += char.IsLowSurrogate(character) ? (highSurrogate ? 1 : 3) : character <= 0x7f ? 1 : character <= 0x7ff ? 2 : 3;
            highSurrogate = char.IsHighSurrogate(character);
            if (EndsWith(pending, delimiter))
            {
                string record = pending.ToString(0, pending.Length - delimiter.Length);
                if (Encoding.UTF8.GetByteCount(record) > maximum) throw new InvalidDataException("RecordTooLarge");
                pending.Clear(); pendingBytes = 0; highSurrogate = false;
                yield return record;
            }
            // A complete delimiter is excluded from the record limit. The three-byte margin
            // also preserves the old replacement-byte semantics for unusual UTF-16 delimiters.
            else if (pendingBytes > (long)maximum + delimiterBytes + 3) throw new InvalidDataException("RecordTooLarge");
        }
        // A partial delimiter at a chunk boundary is still an unfinished fragment, as before.
        if (pendingBytes > maximum) throw new InvalidDataException("RecordTooLarge");
    }

    /// <summary>Validates EOF and returns an unterminated final record once.</summary>
    public string Finish()
    {
        ObjectDisposedException.ThrowIf(finished, this);
        try
        {
            var characters = new char[2];
            int count = decoder.GetChars([], 0, 0, characters, 0, true);
            return pending.ToString() + new string(characters, 0, count);
        }
        finally { Dispose(); }
    }

    /// <summary>Releases the unfinished buffer, including after analysis failure.</summary>
    public void Dispose() { finished = true; pending = new StringBuilder(); }

    /// <summary>Compares the end of the unfinished record with the delimiter; a record ends at the first complete delimiter.</summary>
    /// <param name="text">Unfinished record.</param>
    /// <param name="suffix">Exact delimiter.</param>
    private static bool EndsWith(StringBuilder text, string suffix)
    {
        int offset = text.Length - suffix.Length;
        if (offset < 0) return false;
        for (int index = 0; index < suffix.Length; index++) if (text[offset + index] != suffix[index]) return false;
        return true;
    }
}
