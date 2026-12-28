using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using Quietly;

/// <summary>Recall journal frames built byte by byte, so every header, order and tail rule of the reader is pinned.</summary>
internal static class RecallJournalCases
{
    /// <summary>Journal identity written in every preamble.</summary>
    private static readonly Guid Identity = Guid.Parse("0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0");

    /// <summary>Registers the cases; each one writes its own journal file.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quiet-journal-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            byte[] a = Frame(1, 1, 0, 0, "ab");

            await run("recall journal reads stdout, stderr and terminal frames in order and counts gaps", async () =>
            {
                Same("1:stdout:0:0:6162|2:stderr:0:2:63|3:terminal:0:3:64|end events=3 stored=4 gaps=0 valid=" + (24 + 3 * 68 + 4),
                    await Read(directory, [a, Frame(2, 2, 0, 2, "c"), Frame(3, 3, 0, 3, "d")]));
                Same("1:stdout:0:0:6162|1:stdout:2:2:63|end events=2 stored=3 gaps=0 valid=" + (24 + 2 * 68 + 3), await Read(directory, [a, Frame(1, 1, 2, 2, "c")]));
                Same("1:stdout:0:0:6162|2:stdout:5:5:63|end events=2 stored=3 gaps=1 valid=" + (24 + 2 * 68 + 3), await Read(directory, [a, Frame(1, 2, 5, 5, "c")]));
                Same("2:stdout:0:1:61|end events=1 stored=1 gaps=1 valid=" + (24 + 68 + 1), await Read(directory, [Frame(1, 2, 0, 1, "a")]));
                Same("end events=0 stored=0 gaps=0 valid=24", await Read(directory, []));
                byte[] block = new byte[1048576];
                string full = await Read(directory, [Frame(1, 1, 0, 0, block)]);
                Require(full.EndsWith("end events=1 stored=1048576 gaps=0 valid=" + (24 + 68 + 1048576), StringComparison.Ordinal), "A full block was refused: " + full[^60..]);
            });

            await run("recall journal refuses each order violation alone", async () =>
            {
                (byte[][] Frames, string Label)[] refused =
                [
                    ([Frame(1, 0, 0, 0, "a")], "sequence zero"),
                    ([Frame(1, 2, 0, 1, "ab"), Frame(1, 1, 2, 3, "c")], "sequence going back"),
                    ([a, Frame(2, 1, 0, 2, "c")], "sequence repeated on another stream"),
                    ([a, Frame(1, 2, 1, 2, "c")], "stream offset going back"),
                    ([a, Frame(2, 2, 0, 1, "c")], "observed offset going back"),
                    ([a, Frame(1, 2, 5, 2, "c")], "stream gap wider than the observed gap"),
                    ([Frame(1, 3, 0, 1, "a")], "sequence ahead of the observed offset"),
                    ([Frame(1, 1, -1, 0, "a")], "negative stream offset"),
                ];
                foreach (var (frames, label) in refused)
                    Require((await Read(directory, frames)).EndsWith("RecallJournalOrderInvalid", StringComparison.Ordinal), "Accepted " + label);
            });

            await run("recall journal refuses a damaged header, stream, checksum or identity", async () =>
            {
                (byte[] Frame, string Code)[] damaged =
                [
                    (Patch(a, 0, 0x50), "RecallJournalHeaderInvalid"), (Patch(a, 5, 1), "RecallJournalHeaderInvalid"), (Patch(a, 6, 1), "RecallJournalHeaderInvalid"),
                    (Patch(a, 7, 1), "RecallJournalHeaderInvalid"), (Frame(1, 1, 0, 0, "ab", count: 0), "RecallJournalHeaderInvalid"),
                    (Frame(1, 1, 0, 0, "ab", count: 1048577), "RecallJournalHeaderInvalid"), (Frame(0, 1, 0, 0, "ab"), "RecallJournalStreamInvalid"),
                    (Frame(4, 1, 0, 0, "ab"), "RecallJournalStreamInvalid"), (Patch(a, 36, (byte)'x'), "RecallJournalIntegrityFailed"),
                    (Patch(a, 40, (byte)(a[40] ^ 0xFF)), "RecallJournalIntegrityFailed"),
                ];
                foreach (var (frame, code) in damaged)
                    Same(code, await Read(directory, [frame]));
                Same("RecallJournalIdentityMismatch", await Read(directory, [a], preamble: Preamble(Guid.NewGuid())));
                byte[] foreign = Preamble(Identity); foreign[0] = (byte)'X';
                Same("RecallJournalIdentityMismatch", await Read(directory, [a], preamble: foreign));
            });

            await run("recall journal checks its length and recovers only a discardable tail after the durable prefix", async () =>
            {
                byte[] b = Frame(1, 2, 2, 2, "cd"), torn = Patch(b, 37, 0), c = Frame(1, 3, 4, 4, "e");
                int end = 24 + a.Length;
                Same("RecallJournalLengthInvalid", await Read(directory, [a], limit: 23));
                Same("RecallJournalLengthInvalid", await Read(directory, [a], limit: end + 1));
                Same("RecallJournalTruncated", await Read(directory, [a], limit: 24 + 35));
                Same("end truncated events=0 stored=0 gaps=0 valid=24", await Read(directory, [a], limit: 24 + 35, recover: true));
                Same("RecallJournalTruncated", await Read(directory, [a], limit: end - 1));
                Same("end truncated events=0 stored=0 gaps=0 valid=24", await Read(directory, [a], limit: end - 1, recover: true));
                byte[] zeros = new byte[100];
                Same("1:stdout:0:0:6162|RecallJournalHeaderInvalid", await Read(directory, [a, zeros]));
                // Without a durable boundary every record is durable, so recovery never discards one.
                Same("1:stdout:0:0:6162|RecallJournalHeaderInvalid", await Read(directory, [a, zeros], recover: true));
                Same("1:stdout:0:0:6162|end truncated events=1 stored=2 gaps=0 valid=" + end, await Read(directory, [a, zeros], recover: true, durable: end));
                Same("1:stdout:0:0:6162|end truncated events=1 stored=2 gaps=0 valid=" + end, await Read(directory, [a, torn], recover: true, durable: end));
                Same("1:stdout:0:0:6162|RecallJournalIntegrityFailed", await Read(directory, [a, torn, c], recover: true, durable: end));
                Same("1:stdout:0:0:6162|RecallJournalHeaderInvalid", await Read(directory, [a, Patch(b, 0, 0x50)], recover: true, durable: end));
                Same("1:stdout:0:0:6162|RecallJournalIntegrityFailed", await Read(directory, [a, torn], recover: true, durable: end + 1));
                Same("1:stdout:0:0:6162|end truncated events=1 stored=2 gaps=0 valid=" + end, await Read(directory, [a, torn], recover: true, durable: end));
            });
        }
        finally { try { Directory.Delete(directory, true); } catch (IOException) { } }
    }

    /// <summary>Builds one authenticated frame.</summary>
    /// <param name="stream">Stream byte: 1 stdout, 2 stderr, 3 terminal.</param>
    /// <param name="sequence">Native sequence.</param>
    /// <param name="offset">Stream offset.</param>
    /// <param name="observed">Combined offset.</param>
    /// <param name="text">ASCII payload.</param>
    /// <param name="count">Optional count written instead of the payload length.</param>
    private static byte[] Frame(int stream, long sequence, long offset, long observed, string text, int? count = null) =>
        Frame(stream, sequence, offset, observed, Encoding.ASCII.GetBytes(text), count);

    /// <summary>Builds one authenticated frame around raw bytes.</summary>
    private static byte[] Frame(int stream, long sequence, long offset, long observed, byte[] payload, int? count = null)
    {
        byte[] header = new byte[36];
        BinaryPrimitives.WriteUInt32LittleEndian(header, 0x32564551);
        header[4] = (byte)stream;
        BinaryPrimitives.WriteInt64LittleEndian(header.AsSpan(8), sequence);
        BinaryPrimitives.WriteInt64LittleEndian(header.AsSpan(16), offset);
        BinaryPrimitives.WriteInt64LittleEndian(header.AsSpan(24), observed);
        BinaryPrimitives.WriteInt32LittleEndian(header.AsSpan(32), count ?? payload.Length);
        byte[] hash = SHA256.HashData([.. header, .. payload]);
        return [.. header, .. payload, .. hash];
    }

    /// <summary>Copies a frame with one byte replaced, without fixing its checksum.</summary>
    private static byte[] Patch(byte[] frame, int index, byte value)
    {
        byte[] copy = (byte[])frame.Clone();
        copy[index] = value;
        return copy;
    }

    /// <summary>Magic and identity that open a journal.</summary>
    private static byte[] Preamble(Guid identity) => [.. "QRECALL2"u8.ToArray(), .. identity.ToByteArray()];

    /// <summary>Writes a journal, reads it to its end or first error, and renders events, counters and the outcome.</summary>
    private static async Task<string> Read(string directory, byte[][] frames, long? limit = null, bool recover = false, long durable = long.MaxValue, byte[]? preamble = null)
    {
        byte[] bytes = [.. preamble ?? Preamble(Identity), .. frames.SelectMany(frame => frame)];
        await File.WriteAllBytesAsync(Path.Combine(directory, "events.bin"), bytes);
        var parts = new List<string>();
        RecallJournalReader reader;
        try { reader = new RecallJournalReader(directory, Identity.ToString("N"), limit ?? bytes.Length, recover, durable); }
        catch (InvalidDataException error) { return error.Message; }
        using (reader)
        {
            try
            {
                while (await reader.ReadNextAsync() is { } item)
                    parts.Add($"{item.Sequence}:{item.Stream}:{item.Offset}:{item.ObservedOffset}:{(item.ByteCount > 16 ? "long" : Convert.ToHexString(item.Bytes))}");
                parts.Add($"end{(reader.TruncatedTail ? " truncated" : "")} events={reader.EventCount} stored={reader.StoredBytes} gaps={reader.GapCount} valid={reader.ValidLength}");
            }
            catch (Exception error) when (error is InvalidDataException or EndOfStreamException) { parts.Add(error.Message); }
        }
        return string.Join("|", parts);
    }

    /// <summary>Compares a rendering with its literal expectation.</summary>
    private static void Same(string expected, string actual) => Require(actual == expected, $"Expected {expected}, read {actual}");

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
