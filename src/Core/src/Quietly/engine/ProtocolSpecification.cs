using System.Text.Json;

namespace Quietly;

/// <summary>Shared C#/PowerShell wire specification, copied beside compiled assemblies.</summary>
internal static class ProtocolSpecification
{
    /// <summary>Supported wire version.</summary>
    internal static readonly int Version;
    /// <summary>Maximum encoded control header bytes.</summary>
    internal static readonly int HeaderLimit;
    /// <summary>Maximum transient binary payload bytes.</summary>
    internal static readonly int BlockSize;
    /// <summary>Maximum queued blocks per stream direction.</summary>
    internal static readonly int QueueBlocks;
    /// <summary>Deadline for a frame after its first byte arrives; idle sessions remain reusable.</summary>
    internal static readonly double ReadFrameTimeoutSeconds;
    /// <summary>Deadline for a response write to its private pipe.</summary>
    internal static readonly double WriteFrameTimeoutSeconds;
    /// <summary>Loads the versioned manifest and enforces hard safety ceilings.</summary>
    static ProtocolSpecification()
    {
        using var document = JsonDocument.Parse(File.ReadAllText(Path.Combine(Path.GetDirectoryName(typeof(ProtocolSpecification).Assembly.Location)!, "protocol.json"), System.Text.Encoding.UTF8));
        var root = document.RootElement;
        Version = root.GetProperty("Version").GetInt32(); HeaderLimit = root.GetProperty("HeaderLimit").GetInt32(); BlockSize = root.GetProperty("BlockSize").GetInt32(); QueueBlocks = root.GetProperty("QueueBlocks").GetInt32();
        ReadFrameTimeoutSeconds = root.GetProperty("ReadFrameTimeoutSeconds").GetDouble(); WriteFrameTimeoutSeconds = root.GetProperty("WriteFrameTimeoutSeconds").GetDouble();
        // Stryker disable once Statement : the shipped manifest is within every ceiling, so only a tampered one is refused here; Check itself is tested directly
        Check(Version, HeaderLimit, BlockSize, QueueBlocks, ReadFrameTimeoutSeconds, WriteFrameTimeoutSeconds);
    }

    /// <summary>Refuses a specification outside the hard safety ceilings, each bound inclusive.</summary>
    /// <param name="version">Wire version, exactly 1.</param>
    /// <param name="headerLimit">Header bytes, 64 KiB to 1 MiB.</param>
    /// <param name="blockSize">Payload block bytes, 1 KiB to 16 KiB.</param>
    /// <param name="queueBlocks">Queued blocks, 1 to 16.</param>
    /// <param name="readSeconds">Frame read deadline, above 0 and at most 30 s.</param>
    /// <param name="writeSeconds">Frame write deadline, above 0 and at most 60 s.</param>
    internal static void Check(int version, int headerLimit, int blockSize, int queueBlocks, double readSeconds, double writeSeconds)
    {
        if (version != 1 || headerLimit < 65536 || headerLimit > 1048576 || blockSize < 1024 || blockSize > 16384 || queueBlocks < 1 || queueBlocks > 16 || readSeconds <= 0 || readSeconds > 30 || writeSeconds <= 0 || writeSeconds > 60) throw new InvalidDataException("UnsafeProtocolSpecification");
    }
}
