using System.Text;

namespace Quietly;

/// <summary>Appends to one file, as bytes, what a call delivers to its callbacks. The first failure stops the writing and is kept for the call to report; no later append throws.</summary>
internal sealed class RecordLog : IDisposable
{
    private readonly Stream stream;

    /// <summary>Wraps an open destination.</summary>
    /// <param name="stream">Writable stream, owned by the log from now on.</param>
    internal RecordLog(Stream stream) => this.stream = stream;

    /// <summary>Message of the first failed append or flush; null while the log is whole.</summary>
    internal string? Failure { get; private set; }

    /// <summary>Reads the caller's text as the absolute path of a file.</summary>
    /// <param name="text">Caller text, absolute or relative.</param>
    /// <param name="directory">Directory a relative path starts from.</param>
    /// <exception cref="InvalidOperationException">InvalidLogFile for a blank text, a NUL character or a path that ends like a directory.</exception>
    internal static string Resolve(string text, string directory)
    {
        if (string.IsNullOrWhiteSpace(text) || text.Contains('\0') || Path.EndsInDirectorySeparator(text))
            throw new InvalidOperationException("InvalidLogFile: name a file.");
        return Path.GetFullPath(text, directory);
    }

    /// <summary>Opens the file for appending and creates it when it is missing.</summary>
    /// <param name="path">Absolute path from <see cref="Resolve"/>.</param>
    /// <exception cref="InvalidOperationException">LogFileLinkRejected, InvalidLogFile, LogFileParentMissing, or LogFileWriteFailed when the file cannot be opened.</exception>
    internal static RecordLog Open(string path)
    {
        if (PathGuard.HasLinkedAncestor(path)) throw new InvalidOperationException("LogFileLinkRejected");
        if (Directory.Exists(path)) throw new InvalidOperationException("InvalidLogFile: name a file.");
        if (!Directory.Exists(Path.GetDirectoryName(path))) throw new InvalidOperationException("LogFileParentMissing");
        // Readers may follow the file while the call runs.
        try { return new RecordLog(new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.Read)); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { throw new InvalidOperationException("LogFileWriteFailed: " + error.Message); }
    }

    /// <summary>Appends bytes as they are.</summary>
    /// <param name="bytes">Unframed block, or the last record of a stream that no terminator ended.</param>
    internal void Bytes(ReadOnlySpan<byte> bytes)
    {
        if (Failure is not null) return;
        try { stream.Write(bytes); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Failure = error.Message; }
    }

    /// <summary>Appends one byte record and the byte that ended it.</summary>
    /// <param name="record">Record without its terminator.</param>
    /// <param name="terminator">Record byte of the call.</param>
    internal void Record(ReadOnlySpan<byte> record, byte terminator)
    {
        Bytes(record);
        Bytes([terminator]);
    }

    /// <summary>Appends text as UTF-8, followed by the terminator the tool wrote.</summary>
    /// <param name="text">Record or decoded chunk.</param>
    /// <param name="terminator">Line ending or record character; empty for a chunk and for an unterminated last record.</param>
    internal void Text(string text, string terminator)
    {
        Bytes(Encoding.UTF8.GetBytes(text));
        Bytes(Encoding.UTF8.GetBytes(terminator));
    }

    /// <summary>Hands what was appended to the operating system, so a reader of the file sees it.</summary>
    internal void Flush()
    {
        if (Failure is not null) return;
        try { stream.Flush(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Failure = error.Message; }
    }

    /// <summary>Closes the file. The call flushed and reported before: a failure here has no record left to lose.</summary>
    public void Dispose()
    {
        try { stream.Dispose(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}
