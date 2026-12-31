using System.Buffers.Binary;
using System.Security.Cryptography;

namespace Quietly;

/// <summary>Explicit append-only disk recording, with constant metadata and synchronized checkpoints.</summary>
public sealed class RecallJournalWriter : IAsyncDisposable
{
    private readonly FileStream journal;
    private readonly FileStream ownership;
    private readonly Dictionary<string, long> streamEnds = new(StringComparer.Ordinal);
    /// <summary>Clock of the two-second checkpoint interval.</summary>
    private TimeProvider clock = TimeProvider.System;
    /// <summary>Timestamp of the last checkpoint, or of the creation, on <see cref="clock"/>.</summary>
    private long checkpointStart = TimeProvider.System.GetTimestamp();
    private RecallJournalMetadata metadata;
    private long sequence, observedEnd, checkpointBytes;
    private bool finished, failed;
    /// <summary>Owned capture directory.</summary>
    public string DirectoryPath { get; }
    /// <summary>Clock of the checkpoint interval; setting it restarts the interval on the new clock.</summary>
    internal TimeProvider Clock { get => clock; set { clock = value; checkpointStart = value.GetTimestamp(); } }
    /// <summary>Stable identity assigned before native execution.</summary>
    public string RecallId => metadata.RecallId;
    /// <summary>Retains identity and confirmed record boundaries when persistence finalization fails.</summary>
    public RecallCapture FailedSnapshot() => new(DirectoryPath, metadata with { State = "Failed", SourceComplete = false }, false);

    /// <summary>Owns initialized file handles after the initial checkpoint has succeeded.</summary>
    /// <param name="directory">New recording directory.</param>
    /// <param name="metadata">Initial durable metadata.</param>
    /// <param name="journal">Append-only payload stream.</param>
    /// <param name="ownership">Exclusive recording lease.</param>
    private RecallJournalWriter(string directory, RecallJournalMetadata metadata, FileStream journal, FileStream ownership)
    { DirectoryPath = directory; this.metadata = metadata; this.journal = journal; this.ownership = ownership; }

    /// <summary>Creates a new directory and initial durable manifest; never overwrites an artifact.</summary>
    /// <param name="directory">New explicit directory.</param>
    /// <param name="id">Canonical identity.</param>
    /// <param name="name">Optional label.</param>
    /// <param name="settings">Inert decoding settings.</param>
    /// <param name="argvString">Optional original display command.</param>
    /// <param name="redacted">Whether the writer receives only redacted output; the manifest says so from its first checkpoint.</param>
    public static Task<RecallJournalWriter> CreateAsync(string directory, string id, string? name, RecallAnalysisSettings settings, string? argvString = null, bool redacted = false) =>
        CreateAsync(directory, id, name, settings, argvString, RecallStore.WriteManifestAsync, redacted);

    /// <summary>Creates the journal and publishes its first manifest through one step, releasing both files if a step fails.</summary>
    /// <param name="directory">New capture directory; it must not exist.</param>
    /// <param name="id">Capture identity.</param>
    /// <param name="name">Optional capture name.</param>
    /// <param name="settings">Analysis settings stored with the capture.</param>
    /// <param name="argvString">Optional original command line.</param>
    /// <param name="publish">Writes the manifest of a directory.</param>
    /// <param name="redacted">Whether the writer receives only redacted output; the manifest says so from its first checkpoint.</param>
    internal static async Task<RecallJournalWriter> CreateAsync(string directory, string id, string? name, RecallAnalysisSettings settings, string? argvString, Func<string, RecallJournalMetadata, Task> publish, bool redacted = false)
    {
        directory = Path.GetFullPath(directory);
        if (System.IO.Directory.Exists(directory) || File.Exists(directory)) throw new IOException("RecallDestinationExists");
        var metadata = new RecallJournalMetadata
        {
            ArgvString = argvString, Redacted = redacted, RecallId = RecallStore.NormalizeId(id), RecallName = name, Settings = settings,
        };
        RecallStore.Validate(metadata);
        RecallStore.EnsureManifestCapacity(metadata);
        RecallPrivateFiles.CreateDirectory(directory);
        var ownership = RecallPrivateFiles.CreateNew(Path.Combine(directory, "writer.lock"), FileAccess.ReadWrite, FileShare.None, 4096, FileOptions.None);
        try { return await OpenJournalAsync(directory, metadata, ownership, publish); }
        catch { await ownership.DisposeAsync(); throw; }
    }

    /// <summary>Writes the journal preamble and publishes the first manifest, releasing the journal if a step fails.</summary>
    /// <param name="directory">New capture directory holding the writer lock.</param>
    /// <param name="metadata">Validated first manifest.</param>
    /// <param name="ownership">Writer lock, released by the caller on failure.</param>
    /// <param name="publish">Writes the manifest of a directory.</param>
    private static async Task<RecallJournalWriter> OpenJournalAsync(string directory, RecallJournalMetadata metadata, FileStream ownership, Func<string, RecallJournalMetadata, Task> publish)
    {
        var journal = RecallPrivateFiles.CreateNew(Path.Combine(directory, "events.bin"), FileAccess.ReadWrite, FileShare.Read, 65536, FileOptions.Asynchronous);
        try
        {
            byte[] preamble = new byte[RecallJournalReader.PreambleLength];
            RecallJournalReader.Magic.CopyTo(preamble); Guid.ParseExact(metadata.RecallId, "N").TryWriteBytes(preamble.AsSpan(8));
            await journal.WriteAsync(preamble);
            // Flush(true) writes the buffered preamble before the manifest names the journal, and asks the system to persist it.
            // Stryker disable once Boolean : Flush(false) writes the same bytes; only device-level persistence differs, which no test can observe.
            journal.Flush(true);
            await publish(directory, metadata);
            return new(directory, metadata, journal, ownership);
        }
        catch { await journal.DisposeAsync(); throw; }
    }

    /// <summary>Appends a native block in its caller-observed order without retaining prior content.</summary>
    /// <param name="stream">Native stream.</param>
    /// <param name="bytes">Transient native bytes.</param>
    public async Task AppendAsync(string stream, byte[] bytes)
    {
        if (bytes.Length == 0) return;
        streamEnds.TryGetValue(stream, out long offset);
        await AppendEventAsync(new(checked(sequence + 1), stream, offset, observedEnd, bytes));
    }

    /// <summary>Preserves original sequence and offsets when explicitly saving an existing capture.</summary>
    /// <param name="item">Immutable original slice.</param>
    public async Task AppendEventAsync(RecallEvent item)
    {
        if (finished || failed) throw new InvalidOperationException("RecallWriterNotRecording");
        try
        {
            streamEnds.TryGetValue(item.Stream, out long end);
            if (item.Sequence < sequence || item.Offset < end || item.ObservedOffset < observedEnd) throw new InvalidDataException("RecallJournalOrderInvalid");
            // Both ends are checked before any frame is written, so an overflowing event leaves the journal unchanged and the offsets of its frames cannot overflow.
            long streamEnd = checked(item.Offset + item.ByteCount), observedAfter = checked(item.ObservedOffset + item.ByteCount);
            // Every event holds at least one byte and advances the observed end, so no counter below can reach long.MaxValue.
            if (item.ObservedOffset > observedEnd) metadata = metadata with { GapCount = metadata.GapCount + 1 };
            // The loop ends on a frame of no byte, so a changed condition writes too little or throws, and never spins.
            for (int at = 0, count; (count = Math.Min(RecallJournalReader.MaximumBlock, item.ByteCount - at)) != 0;)
            {
                byte[] frame = new byte[RecallJournalReader.HeaderLength + count + RecallJournalReader.HashLength];
                BinaryPrimitives.WriteUInt32LittleEndian(frame, 0x32564551);
                // A RecallEvent admits only stdout, stderr and terminal.
                frame[4] = item.Stream switch { "stdout" => 1, "stderr" => 2, _ => 3 };
                BinaryPrimitives.WriteInt64LittleEndian(frame.AsSpan(8), item.Sequence);
                BinaryPrimitives.WriteInt64LittleEndian(frame.AsSpan(16), item.Offset + at);
                BinaryPrimitives.WriteInt64LittleEndian(frame.AsSpan(24), item.ObservedOffset + at);
                BinaryPrimitives.WriteInt32LittleEndian(frame.AsSpan(32), count);
                item.Content.Span.Slice(at, count).CopyTo(frame.AsSpan(RecallJournalReader.HeaderLength));
                SHA256.HashData(frame.AsSpan(0, RecallJournalReader.HeaderLength + count), frame.AsSpan(RecallJournalReader.HeaderLength + count));
                await journal.WriteAsync(frame);
                metadata = metadata with { StoredBytes = metadata.StoredBytes + count, EventCount = metadata.EventCount + 1, JournalLength = journal.Position };
                at += count;
            }
            sequence = item.Sequence; observedEnd = observedAfter; streamEnds[item.Stream] = streamEnd;
            metadata = metadata with { ReceivedBytes = observedEnd };
            await journal.FlushAsync();
            if (metadata.StoredBytes - checkpointBytes >= 4 * 1024 * 1024 || clock.GetElapsedTime(checkpointStart) >= TimeSpan.FromSeconds(2)) await CheckpointAsync();
        }
        catch { failed = true; throw; }
    }

    /// <summary>Confirms a synchronized filesystem checkpoint without claiming physical device guarantees.</summary>
    public async Task CheckpointAsync()
    {
        if (finished) throw new InvalidOperationException("RecallWriterFinished");
        // A successful append already flushed its frames to the file; Flush(true), which has no asynchronous equivalent, asks the system to persist them.
        // Stryker disable once Statement,Boolean : the frames already reached the file, so only device-level persistence differs, which no test can observe.
        journal.Flush(true);
        metadata = metadata with { DurableBytes = metadata.StoredBytes, UpdatedUtc = DateTimeOffset.UtcNow };
        await RecallStore.WriteManifestAsync(DirectoryPath, metadata);
        checkpointBytes = metadata.StoredBytes; checkpointStart = clock.GetTimestamp();
    }

    /// <summary>Finalizes source metadata and releases ownership before returning a lazy disk snapshot.</summary>
    /// <param name="sourceComplete">Native drainage result.</param>
    /// <param name="status">Original native execution status.</param>
    /// <param name="receivedBytes">Optional original observed count for a partial memory capture.</param>
    /// <param name="parentId">Optional transformed-artifact provenance.</param>
    /// <param name="transformation">Optional transformation label.</param>
    /// <param name="redactions">Markers written in the output of a redacted call; null for raw output.</param>
    /// <param name="argvString">Command line as it reads at the end of the call, when it differs from the one the writer was created with: a redacted call knows its masked command line only then.</param>
    public async Task<RecallCapture> CompleteAsync(bool sourceComplete, RecallSourceStatus? status, long? receivedBytes = null, string? parentId = null, string? transformation = null, long? redactions = null, string? argvString = null)
    {
        if (finished) throw new InvalidOperationException("RecallWriterFinished");
        long received = receivedBytes ?? observedEnd;
        if (received < observedEnd) throw new InvalidDataException("RecallReceivedCountInvalid");
        metadata = metadata with { State = failed ? "Failed" : "Completed", SourceComplete = sourceComplete && !failed, SourceStatus = status, ReceivedBytes = received, GapCount = metadata.GapCount + (received > observedEnd ? 1 : 0), ParentCaptureId = parentId, Transformation = transformation, Redactions = redactions, ArgvString = argvString ?? metadata.ArgvString };
        try { await CheckpointAsync(); }
        finally { finished = true; await journal.DisposeAsync(); await ownership.DisposeAsync(); }
        return await RecallStore.OpenDirectoryAsync(DirectoryPath);
    }

    /// <summary>Closes a recording without falsely marking it complete; recoverable records remain on disk.</summary>
    public async ValueTask DisposeAsync()
    {
        // Disposing a released file again does nothing, so a completed writer needs no guard.
        finished = true;
        try { await journal.DisposeAsync(); } finally { await ownership.DisposeAsync(); }
    }
}
