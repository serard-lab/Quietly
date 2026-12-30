using System.Buffers;
using System.Text;
using System.Text.Unicode;

namespace Quietly.Git;

/// <summary>Rewrites the paths Git wrote in its quoted form as their bytes, in the lines of one command, so that a redaction reads each path the way its caller names it.</summary>
/// <remarks>
/// Git quotes a path that holds a quote, a backslash, a control byte or, unless core.quotePath is false, a non-ASCII byte.
/// Only a line that names paths is read, and only where its command puts a path: the body of a patch, a message and the
/// content of a file are left as written. A path whose bytes are not UTF-8, or that holds a control character or starts
/// with a quote, keeps its quoted form: unquoted it would break the line it stands in.
/// </remarks>
public sealed class GitQuotedOutput
{
    /// <summary>Where the lines of a command name paths.</summary>
    private enum Lines
    {
        /// <summary>Nowhere this class knows: every line is left as written.</summary>
        None,
        /// <summary>Any field of any line: status, in its short, porcelain and long forms.</summary>
        Status,
        /// <summary>The headers of a patch, and a whole tab-separated field of the other lines: diff, log, show, ls-files, ls-tree.</summary>
        Paths,
        /// <summary>The filename line of a porcelain blame.</summary>
        Blame,
    }

    /// <summary>Starts of the patch lines that name paths.</summary>
    private static readonly byte[][] Headers =
    [
        "diff --git "u8.ToArray(), "diff --cc "u8.ToArray(), "diff --combined "u8.ToArray(), "--- "u8.ToArray(), "+++ "u8.ToArray(),
        "rename from "u8.ToArray(), "rename to "u8.ToArray(), "copy from "u8.ToArray(), "copy to "u8.ToArray(), "Binary files "u8.ToArray(),
    ];

    /// <summary>Where the lines of this command name paths.</summary>
    private readonly Lines lines;

    /// <summary>True between the header of a hunk and the first line that is not part of its body.</summary>
    private bool hunk;

    /// <summary>Starts reading the output of one Git command.</summary>
    /// <param name="command">Git command name, such as <c>status</c>; null when the argument list names none.</param>
    /// <param name="arguments">Arguments after the command name.</param>
    public GitQuotedOutput(string? command, string[] arguments)
    {
        lines = command switch
        {
            "status" => Lines.Status,
            "blame" or "annotate" => Lines.Blame,
            // show <revision>:<path> writes the content of a file, which names no path.
            "show" when arguments.Any(argument => !argument.StartsWith('-') && argument.Contains(':')) => Lines.None,
            "diff" or "diff-tree" or "diff-index" or "diff-files" or "log" or "show" or "whatchanged" or "stash" or "ls-files" or "ls-tree" => Lines.Paths,
            _ => Lines.None,
        };
    }

    /// <summary>Decodes the quoted paths of one text line.</summary>
    /// <param name="line">Line without its terminator.</param>
    /// <returns>The line with its quoted paths as text, or null when it holds none to decode.</returns>
    public string? Decode(string line) => Decode(Encoding.UTF8.GetBytes(line)) is { } decoded ? Encoding.UTF8.GetString(decoded) : null;

    /// <summary>Decodes the quoted paths of one line read as bytes.</summary>
    /// <param name="line">Line without its terminator.</param>
    /// <returns>The line with its quoted paths as their bytes, or null when it holds none to decode.</returns>
    public byte[]? Decode(byte[] line)
    {
        if (lines == Lines.None) return null;
        ReadOnlySpan<byte> text = line;
        if (text.StartsWith("@@"u8)) { hunk = true; return null; }
        if (hunk)
        {
            // An empty line is a context line that lost its leading space.
            if (text.Length == 0 || text[0] is (byte)'+' or (byte)'-' or (byte)' ' or (byte)'\\') return null;
            hunk = false;
        }
        if (lines == Lines.Blame && !text.StartsWith("filename "u8)) return null;
        // In a line that names paths a path follows a space or a tab; in a list it is a whole tab-separated field.
        bool spaced = lines != Lines.Paths || Header(text);
        var token = new ArrayBufferWriter<byte>();
        ArrayBufferWriter<byte>? output = null;
        int copied = 0;
        for (int index = 0; index < text.Length; index++)
        {
            if (text[index] != (byte)'"' || !(index == 0 || Separates(text[index - 1], spaced))) continue;
            int end = Unquote(text, index, token);
            if (end < 0 || !(end == text.Length || Separates(text[end], spaced))) continue;
            output ??= new ArrayBufferWriter<byte>(text.Length);
            output.Write(text[copied..index]);
            output.Write(token.WrittenSpan);
            copied = end;
            index = end - 1;
        }
        if (output is null) return null;
        output.Write(text[copied..]);
        return output.WrittenSpan.ToArray();
    }

    /// <summary>True for a patch line that names paths.</summary>
    private static bool Header(ReadOnlySpan<byte> line)
    {
        foreach (byte[] start in Headers) if (line.StartsWith(start)) return true;
        return false;
    }

    /// <summary>True for a byte that ends one field and starts the next.</summary>
    private static bool Separates(byte item, bool spaced) => item == (byte)'\t' || (spaced && item == (byte)' ');

    /// <summary>Decodes the quoted path that starts at a double quote.</summary>
    /// <param name="line">Line being read.</param>
    /// <param name="start">Index of the opening quote.</param>
    /// <param name="token">Receives the bytes of the path.</param>
    /// <returns>Index after the closing quote, or -1 when what starts there is not a path to decode.</returns>
    private static int Unquote(ReadOnlySpan<byte> line, int start, ArrayBufferWriter<byte> token)
    {
        token.ResetWrittenCount();
        bool escaped = false;
        for (int index = start + 1; index < line.Length; index++)
        {
            byte item = line[index];
            // Without an escape the quotes hold the bytes of the path already: a redaction reads them where they are.
            if (item == (byte)'"') return escaped && Plain(token.WrittenSpan) ? index + 1 : -1;
            if (item == (byte)'\\')
            {
                escaped = true;
                if (++index >= line.Length) return -1;
                item = line[index];
                if (item is >= (byte)'0' and <= (byte)'3')
                {
                    if (index + 2 >= line.Length || line[index + 1] is < (byte)'0' or > (byte)'7' || line[index + 2] is < (byte)'0' or > (byte)'7') return -1;
                    item = (byte)((item - '0') * 64 + (line[index + 1] - '0') * 8 + line[index + 2] - '0');
                    index += 2;
                }
                // The named escapes other than these two stand for control characters.
                else if (item is not ((byte)'"' or (byte)'\\')) return -1;
            }
            token.GetSpan(1)[0] = item;
            token.Advance(1);
        }
        return -1;
    }

    /// <summary>True for a path that can stand unquoted in its line: UTF-8 text without a control character, that does not start with a quote.</summary>
    private static bool Plain(ReadOnlySpan<byte> path)
    {
        if (path[0] == (byte)'"' || !Utf8.IsValid(path)) return false;
        foreach (byte item in path) if (item < 32 || item == 127) return false;
        return true;
    }
}
