using System.Text;

namespace Quietly;

/// <summary>How a text stream is cut into records.</summary>
public enum TextFraming
{
    /// <summary>No records: each decoded block is delivered as it arrives.</summary>
    Chunks,
    /// <summary>A line feed ends a record; a carriage return directly before it belongs to the terminator.</summary>
    Lf,
    /// <summary>Only a carriage return directly followed by a line feed ends a record; a lone line feed is content.</summary>
    CrLf,
    /// <summary>One chosen character ends a record.</summary>
    Character,
}

/// <summary>One framed record and the exact terminator the tool wrote after it.</summary>
/// <param name="Text">Record without its terminator.</param>
/// <param name="Terminator">Characters that ended the record.</param>
public readonly record struct TextRecord(string Text, string Terminator);

/// <summary>Caller-local strict text decoding and record framing, without IPC or callbacks.</summary>
/// <remarks>The records of a stream never depend on where its blocks were cut.</remarks>
public sealed class TextStreamState : IDisposable
{
    /// <summary>Incremental strict decoder for exactly one native stream.</summary>
    private readonly Decoder decoder;
    /// <summary>How records end.</summary>
    private readonly TextFraming framing;
    /// <summary>Character that completes a terminator.</summary>
    private readonly char last;
    /// <summary>Maximum UTF-8 bytes in a record, its terminator excluded.</summary>
    private readonly int maximum;
    /// <summary>Only the current unfinished record, never the complete native document.</summary>
    private StringBuilder pending = new();
    /// <summary>UTF-8 byte count of the unfinished record.</summary>
    private long pendingBytes;
    /// <summary>Whether the last pending UTF-16 character is a high surrogate.</summary>
    private bool highSurrogate;
    /// <summary>Whether the unfinished record ends with a carriage return that a line feed would turn into a terminator.</summary>
    private bool carriage;
    /// <summary>Rejects reuse after completion or disposal.</summary>
    private bool finished;

    /// <summary>Creates state without retaining any native input.</summary>
    /// <param name="framing">How records end.</param>
    /// <param name="maximum">Maximum UTF-8 record bytes, excluding the terminator, whatever the native encoding.</param>
    /// <param name="character">Terminator of <see cref="TextFraming.Character"/>; ignored otherwise.</param>
    /// <param name="encoding">Strict encoding of the native stream; UTF-8 when null.</param>
    public TextStreamState(TextFraming framing, int maximum, char character = '\0', Encoding? encoding = null)
    {
        if (maximum < 1) throw new ArgumentOutOfRangeException(nameof(maximum));
        this.framing = framing; this.maximum = maximum;
        last = framing == TextFraming.Character ? character : '\n';
        decoder = (encoding ?? StrictUtf8.Instance).GetDecoder();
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

    /// <summary>Yields the text of each complete record lazily, retaining only its unfinished suffix.</summary>
    /// <param name="text">Decoded chunk; caller still owns callback dispatch.</param>
    public IEnumerable<string> Frame(string text) => Records(text).Select(record => record.Text);

    /// <summary>Yields each complete record with its terminator lazily, retaining only its unfinished suffix.</summary>
    /// <param name="text">Decoded chunk; caller still owns callback dispatch.</param>
    /// <exception cref="InvalidDataException">RecordTooLarge, as soon as a record cannot fit.</exception>
    public IEnumerable<TextRecord> Records(string text)
    {
        ObjectDisposedException.ThrowIf(finished, this);
        if (framing == TextFraming.Chunks) throw new InvalidOperationException("RecordDelimiterMissing");
        foreach (char character in text)
        {
            if (character == last && (framing != TextFraming.CrLf || carriage))
            {
                string record = pending.ToString(0, pending.Length - (carriage ? 1 : 0));
                string terminator = carriage ? "\r\n" : last.ToString();
                pending.Clear(); pendingBytes = 0; highSurrogate = false; carriage = false;
                yield return new TextRecord(record, terminator);
                continue;
            }
            pending.Append(character);
            pendingBytes += char.IsLowSurrogate(character) ? (highSurrogate ? 1 : 3) : character <= 0x7f ? 1 : character <= 0x7ff ? 2 : 3;
            highSurrogate = char.IsHighSurrogate(character);
            // A carriage return may still become part of a terminator, so it is not counted until the next character.
            carriage = character == '\r' && framing != TextFraming.Character;
            if (pendingBytes - (carriage ? 1 : 0) > maximum) throw new InvalidDataException("RecordTooLarge");
        }
    }

    /// <summary>Validates EOF and returns an unterminated final record once.</summary>
    /// <exception cref="InvalidDataException">RecordTooLarge, when a final carriage return makes the last record exceed the limit.</exception>
    public string Finish()
    {
        ObjectDisposedException.ThrowIf(finished, this);
        try
        {
            var characters = new char[2];
            int count = decoder.GetChars([], 0, 0, characters, 0, true);
            // Without a line feed, a final carriage return is content: it alone can bring the record over the limit here.
            if (pendingBytes > maximum) throw new InvalidDataException("RecordTooLarge");
            return pending.ToString() + new string(characters, 0, count);
        }
        finally { Dispose(); }
    }

    /// <summary>Releases the unfinished buffer, including after analysis failure.</summary>
    public void Dispose() { finished = true; pending = new StringBuilder(); }
}
