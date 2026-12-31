using System.Buffers;
using System.Runtime.InteropServices;
using System.Text;

namespace Quietly;

/// <summary>A refusal of the redaction itself. Its message is a stable code and a fixed explanation: it never carries a value.</summary>
internal sealed class RedactionException(string message) : InvalidOperationException(message);

/// <summary>The values one call tree must never show, each with the label whose marker replaces it. Matching is ordinal, on bytes and on characters; values are never removed.</summary>
internal sealed class RedactionRegistry
{
    /// <summary>Most values one call tree registers.</summary>
    internal const int MaximumValues = 256;
    /// <summary>Most UTF-8 bytes the registered values hold together, every line-ending form counted.</summary>
    internal const int MaximumBytes = 65536;

    /// <summary>Label of each registered form of a value.</summary>
    private readonly Dictionary<string, int> forms = new(StringComparer.Ordinal);
    /// <summary>Labels in the order they were first used.</summary>
    private readonly List<string> labels = [];
    /// <summary>Replacements made under each label.</summary>
    private readonly List<long> counts = [];
    private Table<byte> bytes = new([], []);
    /// <summary>Replaced whole when a value is registered, so that a dashboard on another thread masks with one table or the next, never with half of one.</summary>
    private volatile Table<char> characters = new([], []);
    private int values, storedBytes;

    /// <summary>True until a first value is registered: nothing can match.</summary>
    internal bool IsEmpty => forms.Count == 0;

    /// <summary>Replacements made in the output of the call tree.</summary>
    internal long Replacements { get; private set; }

    /// <summary>Replacements under each label, in the order the labels were first used.</summary>
    internal IEnumerable<KeyValuePair<string, long>> Labels => labels.Select((label, index) => new KeyValuePair<string, long>(label, counts[index]));

    /// <summary>The text that replaces a value registered under a label.</summary>
    /// <param name="label">Valid label.</param>
    internal static string Marker(string label) => "[REDACTED:" + label + "]";

    /// <summary>Registers a value for the rest of the call tree. Registering the same value under the same label again changes nothing.</summary>
    /// <param name="value">Text to hide wherever it appears, as UTF-8 bytes or as characters. A line break in it is matched as LF and as CRLF.</param>
    /// <param name="label">Name shown in place of the value: 1 to 64 letters, digits, underscores, dots or hyphens.</param>
    /// <exception cref="RedactionException">InvalidRedactionLabel, InvalidRedactionValue or RedactionLimitExceeded; nothing was registered.</exception>
    internal void Add(string? value, string? label)
    {
        if (label is null || label.Length is < 1 or > 64 || !label.All(character => char.IsAsciiLetterOrDigit(character) || character is '_' or '.' or '-'))
            throw new RedactionException("InvalidRedactionLabel: use 1 to 64 letters, digits, underscores, dots or hyphens.");
        if (string.IsNullOrEmpty(value)) throw new RedactionException("InvalidRedactionValue: an empty value cannot be redacted.");
        // One value, every way its line breaks can be written.
        string unix = value.Replace("\r\n", "\n", StringComparison.Ordinal);
        string[] written = new[] { value, unix, unix.Replace("\n", "\r\n", StringComparison.Ordinal) }.Distinct(StringComparer.Ordinal).ToArray();
        int known = labels.IndexOf(label);
        if (written.Any(form => forms.TryGetValue(form, out int owner) && owner != known))
            throw new RedactionException("InvalidRedactionLabel: the value is already redacted under another label.");
        string[] added = written.Where(form => !forms.ContainsKey(form)).ToArray();
        if (added.Length == 0) return;
        byte[][] encoded;
        try { encoded = added.Select(form => StrictUtf8.Instance.GetBytes(form)).ToArray(); }
        catch (EncoderFallbackException) { throw new RedactionException("InvalidRedactionValue: the value is not valid text."); }
        // A marker is never matched again: no value may occur inside one, and no marker may hold a value.
        string marker = Marker(label);
        string[] shown = [marker, .. labels.Select(Marker)];
        if (added.Any(form => shown.Any(used => used.Contains(form, StringComparison.Ordinal))))
            throw new RedactionException("InvalidRedactionValue: the value occurs inside a redaction marker.");
        if (forms.Keys.Any(form => marker.Contains(form, StringComparison.Ordinal)))
            throw new RedactionException("InvalidRedactionLabel: the marker of this label would contain a redacted value.");
        int size = encoded.Sum(form => form.Length);
        if (values + 1 > MaximumValues || storedBytes + size > MaximumBytes)
            throw new RedactionException("RedactionLimitExceeded: a call redacts at most 256 values and 65536 bytes.");

        if (known < 0) { known = labels.Count; labels.Add(label); counts.Add(0); }
        foreach (string form in added) forms[form] = known;
        values++;
        storedBytes += size;
        byte[][] byteMarkers = labels.Select(used => Encoding.ASCII.GetBytes(Marker(used))).ToArray();
        char[][] characterMarkers = labels.Select(used => Marker(used).ToCharArray()).ToArray();
        bytes = new Table<byte>(forms.Select(form => (StrictUtf8.Instance.GetBytes(form.Key), form.Value)), byteMarkers);
        characters = new Table<char>(forms.Select(form => (form.Key.ToCharArray(), form.Value)), characterMarkers);
    }

    /// <summary>Masks one whole text.</summary>
    /// <param name="text">Complete text: nothing follows it.</param>
    /// <param name="counted">False for a text that is no output of the tool, such as a command line or an error message.</param>
    internal string Mask(string text, bool counted = true)
    {
        if (IsEmpty || text.Length == 0) return text;
        var output = new ArrayBufferWriter<char>(text.Length);
        bool replaced = false;
        int covered = 0;
        characters.Scan(text, true, output, label => { replaced = true; if (counted) Count(label); }, ref covered);
        return replaced ? new string(output.WrittenSpan) : text;
    }

    /// <summary>Masks one line that a dashboard is about to draw. Safe from any thread while values are registered, and counts nothing: a drawn line is no output of the tool.</summary>
    /// <param name="line">Complete line.</param>
    internal string Display(string line)
    {
        if (line.Length == 0) return line;
        var output = new ArrayBufferWriter<char>(line.Length);
        bool replaced = false;
        int covered = 0;
        characters.Scan(line, true, output, _ => replaced = true, ref covered);
        return replaced ? new string(output.WrittenSpan) : line;
    }

    /// <summary>Masks one whole byte record.</summary>
    /// <param name="record">Complete record: nothing follows it.</param>
    internal byte[] Mask(byte[] record)
    {
        if (IsEmpty || record.Length == 0) return record;
        var output = new ArrayBufferWriter<byte>(record.Length);
        bool replaced = false;
        int covered = 0;
        bytes.Scan(record, true, output, label => { replaced = true; Count(label); }, ref covered);
        return replaced ? output.WrittenSpan.ToArray() : record;
    }

    /// <summary>Masks the start of a byte stream that goes on.</summary>
    /// <param name="input">Bytes not settled yet, oldest first.</param>
    /// <param name="final">True at the end of the stream: nothing can complete a value any more.</param>
    /// <param name="output">Receives the masked bytes.</param>
    /// <param name="covered">Count of leading input bytes that a marker already written replaces; set to that count for the bytes left unsettled.</param>
    /// <returns>Count of input bytes settled. The rest is the start of a value that the following bytes may complete: offer it again with them.</returns>
    internal int Mask(ReadOnlySpan<byte> input, bool final, ArrayBufferWriter<byte> output, ref int covered) => bytes.Scan(input, final, output, Count, ref covered);

    /// <summary>Masks the start of a stream of UTF-16 code units that goes on, under the same rules as the byte form.</summary>
    /// <param name="input">Code units not settled yet, oldest first.</param>
    /// <param name="final">True at the end of the stream.</param>
    /// <param name="output">Receives the masked code units.</param>
    /// <param name="covered">Count of leading units that a marker already written replaces; set to that count for the units left unsettled.</param>
    /// <returns>Count of units settled.</returns>
    internal int Mask(ReadOnlySpan<char> input, bool final, ArrayBufferWriter<char> output, ref int covered) => characters.Scan(input, final, output, Count, ref covered);

    private void Count(int label)
    {
        counts[label]++;
        Replacements++;
    }

    /// <summary>The registered values as sequences of one element type, indexed by their first element.</summary>
    /// <typeparam name="T">Byte or character.</typeparam>
    private sealed class Table<T> where T : unmanaged, IEquatable<T>
    {
        /// <summary>No value starts at this position.</summary>
        private const int None = -1;
        /// <summary>The input ends inside a value that what follows may complete.</summary>
        private const int Open = -2;

        /// <summary>Values by first element, longest first.</summary>
        private readonly Dictionary<T, (T[] Value, int Label)[]> byFirst;
        private readonly T[] firsts;
        private readonly T[][] markers;

        /// <summary>Indexes the values.</summary>
        /// <param name="values">Each value with the index of its label.</param>
        /// <param name="markers">Marker of each label, by index.</param>
        internal Table(IEnumerable<(T[] Value, int Label)> values, T[][] markers)
        {
            byFirst = values.GroupBy(value => value.Value[0]).ToDictionary(group => group.Key, group => group.OrderByDescending(value => value.Value.Length).ToArray());
            firsts = [.. byFirst.Keys];
            this.markers = markers;
        }

        /// <summary>Copies the input to the output with each value replaced by the marker of its label. Values that overlap are replaced together by the marker of the first.</summary>
        /// <param name="input">Elements to mask.</param>
        /// <param name="final">True when nothing follows the input.</param>
        /// <param name="output">Receives the masked elements.</param>
        /// <param name="replaced">Called with the label index of each replacement.</param>
        /// <param name="covered">Count of leading elements that a marker already written replaces, none when it is not positive; set to that count for the elements left unsettled.</param>
        /// <returns>Count of input elements settled; fewer than the input only when it ends inside a possible value and is not final.</returns>
        internal int Scan(ReadOnlySpan<T> input, bool final, ArrayBufferWriter<T> output, Action<int> replaced, ref int covered)
        {
            // Elements before this position are replaced by a marker that is already written.
            int end = covered, position = 0;
            covered = 0;
            // Ends at the search below: a marker never covers more than the input, so its end is outside every one.
            while (true)
            {
                bool inside = position < end;
                if (!inside)
                {
                    int next = input[position..].IndexOfAny(firsts);
                    if (next < 0) { output.Write(input[position..]); return input.Length; }
                    output.Write(input.Slice(position, next));
                    position += next;
                }
                int reach = Match(input, position, final, out int label);
                // Not positive when the open value starts after the last marker.
                if (reach == Open) { covered = end - position; return position; }
                // A value that overlaps a replaced one is replaced with it: no part of it may stay readable beside the marker.
                if (inside) end = Math.Max(end, reach);
                else if (reach == None) output.Write(input.Slice(position, 1));
                else { output.Write(markers[label]); replaced(label); end = reach; }
                position++;
            }
        }

        /// <summary>Finds the longest value that starts at one position.</summary>
        /// <param name="input">Elements being masked.</param>
        /// <param name="start">Position to match at.</param>
        /// <param name="final">True when nothing follows the input.</param>
        /// <param name="label">Label index of the value found.</param>
        /// <returns>The position after the value, <see cref="None"/>, or <see cref="Open"/>.</returns>
        private int Match(ReadOnlySpan<T> input, int start, bool final, out int label)
        {
            label = None;
            if (!byFirst.TryGetValue(input[start], out (T[] Value, int Label)[]? candidates)) return None;
            ReadOnlySpan<T> rest = input[start..];
            foreach ((T[] value, int owner) in candidates)
            {
                // Longest first: a value longer than what is left may still match, and would win over any shorter one.
                if (value.Length > rest.Length) { if (!final && value.AsSpan().StartsWith(rest)) return Open; }
                else if (rest.StartsWith(value)) { label = owner; return start + value.Length; }
            }
            return None;
        }
    }
}

/// <summary>Masks one native stream block by block, so that a value cut by a block boundary is masked like any other.</summary>
/// <param name="registry">Values of the call tree; more may be registered while the stream is read.</param>
/// <param name="utf16">True for a stream of little-endian UTF-16: values are matched on its code units. Any other stream is matched on UTF-8 bytes.</param>
internal sealed class RedactionStream(RedactionRegistry registry, bool utf16 = false)
{
    /// <summary>End of the last block that could be the start of a value, or the first byte of a cut code unit.</summary>
    private byte[] held = [];
    /// <summary>Count of leading held bytes or code units that a marker already written replaces.</summary>
    private int covered;

    /// <summary>Masks the next block.</summary>
    /// <param name="block">Native block.</param>
    /// <returns>The masked bytes that are settled, possibly none; the block itself when nothing is registered.</returns>
    internal byte[] Push(byte[] block)
    {
        // Values are never removed, so nothing but a cut code unit is held before a first value exists.
        if (registry.IsEmpty && held.Length == 0 && (!utf16 || block.Length % 2 == 0)) return block;
        return Settle([.. held, .. block], false);
    }

    /// <summary>Masks what the last block left open, at the end of the stream.</summary>
    internal byte[] Finish() => Settle(held, true);

    /// <summary>Masks the bytes read so far and holds back the ones that what follows may complete.</summary>
    private byte[] Settle(byte[] input, bool final)
    {
        if (!utf16)
        {
            var bytes = new ArrayBufferWriter<byte>(input.Length + 16);
            held = input[registry.Mask(input, final, bytes, ref covered)..];
            return bytes.WrittenSpan.ToArray();
        }
        // The cast leaves out the odd last byte, which waits for its code unit. Every supported platform is little-endian.
        ReadOnlySpan<char> read = MemoryMarshal.Cast<byte, char>(input);
        var units = new ArrayBufferWriter<char>(read.Length + 16);
        int settled = 2 * registry.Mask(read, final, units, ref covered);
        held = input[settled..];
        byte[] masked = MemoryMarshal.AsBytes(units.WrittenSpan).ToArray();
        // Half a code unit at the end of the stream is for the strict decoder to refuse, not for the masking to hide.
        return final ? [.. masked, .. held] : masked;
    }
}
