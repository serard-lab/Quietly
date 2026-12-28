using System.Diagnostics;
using System.Globalization;
using System.Text;

namespace Quietly;

/// <summary>Bounded tail of the isolated engine's own standard error; native commands have their own pipes and never reach it.</summary>
public sealed class EngineDiagnostics
{
    /// <summary>Most recent diagnostic bytes kept in memory; older ones are dropped.</summary>
    internal const int TailSize = 4096;
    /// <summary>How long a closed transport may take to become a process exit.</summary>
    private static readonly TimeSpan ExitGrace = TimeSpan.FromSeconds(2);
    /// <summary>How long the remaining diagnostics may take to arrive once the process is gone.</summary>
    private static readonly TimeSpan DrainGrace = TimeSpan.FromSeconds(1);
    /// <summary>Retained bytes, oldest first.</summary>
    private readonly byte[] tail = new byte[TailSize];
    /// <summary>Guards the tail between the pump and the failure report.</summary>
    private readonly Lock gate = new();
    /// <summary>Number of valid bytes in the tail.</summary>
    private int length;
    /// <summary>True once older bytes were dropped.</summary>
    private bool truncated;
    /// <summary>Pump that keeps the engine from blocking on a full pipe.</summary>
    private readonly Task pump;

    /// <summary>Starts draining the diagnostics stream.</summary>
    /// <param name="source">Engine standard error.</param>
    public EngineDiagnostics(Stream source) => pump = PumpAsync(source);

    /// <summary>Describes a transport failure on one line: exit code when the engine ended by itself, then its last diagnostics.</summary>
    /// <param name="process">Isolated engine, or null when the caller supplied only streams.</param>
    /// <param name="diagnostics">Drained diagnostics, or null when none were redirected.</param>
    /// <param name="error">Transport failure.</param>
    /// <returns>Text to append to the error, empty when nothing is known.</returns>
    internal static string Describe(Process? process, EngineDiagnostics? diagnostics, Exception error)
    {
        // Only a closed pipe announces an exit: a deadline or an invalid frame must not wait for a live engine.
        int? exitCode = ExitCode(process, error is IOException ? ExitGrace : TimeSpan.Zero);
        Kill(process);
        string exit = exitCode is int code ? "; exit=" + FormatExitCode(code) : "";
        string text = diagnostics?.Read() ?? "";
        return exit + (text.Length == 0 ? "" : "; stderr=" + text);
    }

    /// <summary>Writes a Unix exit status in decimal and any other code, such as a Windows HRESULT, in hexadecimal.</summary>
    /// <param name="code">Process exit code.</param>
    internal static string FormatExitCode(int code) => code is >= 0 and <= 255 ? code.ToString(CultureInfo.InvariantCulture) : "0x" + code.ToString("X8", CultureInfo.InvariantCulture);

    /// <summary>Returns the exit code of an engine that ended without being killed.</summary>
    private static int? ExitCode(Process? process, TimeSpan grace)
    {
        try { return process is not null && process.WaitForExit(grace) ? process.ExitCode : null; }
        // Stryker disable once Block : an emptied catch body returns the default, which is this same null
        catch (InvalidOperationException) { return null; /* disposed or never started: no code to report */ }
    }

    /// <summary>Ends an engine whose transport is unusable.</summary>
    private static void Kill(Process? process)
    {
        try { if (process is { HasExited: false }) process.Kill(true); }
        catch (Exception) { /* the transport is already unusable; the original failure is reported */ }
    }

    /// <summary>Waits briefly for the end of the stream, then renders the tail without control characters.</summary>
    private string Read()
    {
        _ = Task.WaitAny([pump], DrainGrace);
        string decoded;
        lock (gate)
        {
            // A dropped prefix may have split a UTF-8 sequence: skip its continuation bytes.
            int start = truncated ? Continuations(tail.AsSpan(0, length)) : 0;
            decoded = Encoding.UTF8.GetString(tail, start, length - start);
        }
        var line = new StringBuilder(decoded.Length);
        foreach (char character in decoded)
        {
            if (!char.IsControl(character) && !char.IsWhiteSpace(character)) line.Append(character);
            else if (line.Length != 0 && line[^1] != ' ') line.Append(' ');
        }
        return line.ToString().TrimEnd();
    }

    /// <summary>Counts the UTF-8 continuation bytes that open a block; a bounded walk, never a loop on an index.</summary>
    /// <param name="bytes">Retained bytes, oldest first.</param>
    private static int Continuations(ReadOnlySpan<byte> bytes)
    {
        int count = 0;
        foreach (byte value in bytes)
        {
            if ((value & 0xC0) != 0x80) break;
            count++;
        }
        return count;
    }

    /// <summary>Copies the stream into the tail until it ends or the owner disposes it.</summary>
    private async Task PumpAsync(Stream source)
    {
        byte[] block = new byte[TailSize];
        try
        {
            int read;
            while ((read = await source.ReadAsync(block).ConfigureAwait(false)) != 0) Append(block.AsSpan(0, read));
        }
        catch (Exception error) when (error is IOException or ObjectDisposedException or OperationCanceledException) { /* the engine was stopped; the tail read so far stays valid */ }
    }

    /// <summary>Appends one block, at most the tail size, and drops the oldest bytes that no longer fit.</summary>
    private void Append(ReadOnlySpan<byte> block)
    {
        lock (gate)
        {
            int dropped = Math.Max(0, length + block.Length - TailSize);
            if (dropped != 0) { tail.AsSpan(dropped, length - dropped).CopyTo(tail); length -= dropped; truncated = true; }
            block.CopyTo(tail.AsSpan(length));
            length += block.Length;
        }
    }
}
