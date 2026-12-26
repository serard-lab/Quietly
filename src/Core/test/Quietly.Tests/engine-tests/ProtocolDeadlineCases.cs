using Quietly;

/// <summary>Frame deadlines and writer exclusion of the protocol, with streams that stall on purpose.</summary>
internal static class ProtocolDeadlineCases
{
    /// <summary>Short deadline that a stalled stream must reach.</summary>
    private static readonly TimeSpan Deadline = TimeSpan.FromMilliseconds(100);
    /// <summary>Bound of every wait of these cases, so a missing deadline fails instead of hanging.</summary>
    private static readonly TimeSpan Bound = TimeSpan.FromSeconds(3);

    /// <summary>Registers the cases; none starts a process.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("protocol specification bounds are inclusive and each one is enforced", () =>
        {
            // Every bound is accepted, then each value just outside one bound alone is refused.
            ProtocolSpecification.Check(1, 65536, 1024, 1, 0.001, 0.001);
            ProtocolSpecification.Check(1, 1048576, 16384, 16, 30, 60);
            (int Version, int Header, int Block, int Queue, double Read, double Write)[] refused =
            [
                (0, 65536, 1024, 1, 1, 1), (2, 65536, 1024, 1, 1, 1), (1, 65535, 1024, 1, 1, 1), (1, 1048577, 1024, 1, 1, 1),
                (1, 65536, 1023, 1, 1, 1), (1, 65536, 16385, 1, 1, 1), (1, 65536, 1024, 0, 1, 1), (1, 65536, 1024, 17, 1, 1),
                (1, 65536, 1024, 1, 0, 1), (1, 65536, 1024, 1, 30.001, 1), (1, 65536, 1024, 1, 1, 0), (1, 65536, 1024, 1, 1, 60.001),
            ];
            foreach (var value in refused)
            {
                bool rejected = false;
                try { ProtocolSpecification.Check(value.Version, value.Header, value.Block, value.Queue, value.Read, value.Write); }
                catch (InvalidDataException error) when (error.Message == "UnsafeProtocolSpecification") { rejected = true; }
                if (!rejected) throw new InvalidOperationException("An unsafe specification was accepted: " + value);
            }
            return Task.CompletedTask;
        });
        await run("a frame whose rest never arrives fails at the read deadline", async () =>
        {
            var read = new Protocol(new StalledStream([12], 0), Stream.Null, Deadline, Bound).ReadAsync(CancellationToken.None);
            try { await read.WaitAsync(Bound); throw new InvalidOperationException("A stalled frame was read"); }
            catch (OperationCanceledException) { }
        });
        await run("a response that cannot be written fails at the write deadline and frees the writer", async () =>
        {
            // A cold serializer must not spend the short deadline of the write that has to succeed.
            await new Protocol(Stream.Null, Stream.Null).WriteAsync(new { Version = ProtocolSpecification.Version }, [7], CancellationToken.None);
            var output = new StalledStream([], 1);
            var protocol = new Protocol(Stream.Null, output, Bound, TimeSpan.FromSeconds(1));
            try { await protocol.WriteAsync(new { Version = ProtocolSpecification.Version }, null, CancellationToken.None).WaitAsync(Bound); throw new InvalidOperationException("A stalled response was written"); }
            catch (OperationCanceledException) { }
            await protocol.WriteAsync(new { Version = ProtocolSpecification.Version }, [7], CancellationToken.None).WaitAsync(Bound);
            Require(output.Written == 1, "The writer stayed held after a failed response");
        });
        await run("concurrent responses are written one at a time", async () =>
        {
            var output = new GatedStream();
            var protocol = new Protocol(Stream.Null, output, Bound, Bound);
            Task first = protocol.WriteAsync(new { Version = ProtocolSpecification.Version, RequestId = "first" }, null, CancellationToken.None);
            await output.Entered.Task.WaitAsync(Bound);
            Task second = protocol.WriteAsync(new { Version = ProtocolSpecification.Version, RequestId = "second" }, null, CancellationToken.None);
            await Task.Delay(Deadline);
            Require(output.Peak == 1 && !second.IsCompleted, "A second response entered the stream during the first");
            output.Gate.SetResult();
            await Task.WhenAll(first, second).WaitAsync(Bound);
            Require(output.Peak == 1 && output.Writes == 2, "The responses were not both written, one at a time");
        });
    }

    /// <summary>Checks an independently known invariant.</summary>
    /// <param name="condition">Required condition.</param>
    /// <param name="message">Diagnostic on failure.</param>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }

    /// <summary>Base of the test streams: not seekable, every unused member unsupported.</summary>
    private abstract class TestStream : Stream
    {
        /// <inheritdoc />
        public override bool CanRead => true;
        /// <inheritdoc />
        public override bool CanSeek => false;
        /// <inheritdoc />
        public override bool CanWrite => true;
        /// <inheritdoc />
        public override long Length => throw new NotSupportedException();
        /// <inheritdoc />
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        /// <inheritdoc />
        public override void Flush() { }
        /// <inheritdoc />
        public override Task FlushAsync(CancellationToken cancellationToken) => Task.CompletedTask;
        /// <inheritdoc />
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        /// <inheritdoc />
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void SetLength(long value) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    /// <summary>Serves its prefix, then stalls reads until cancelled; stalls its first writes the same way.</summary>
    /// <param name="prefix">Bytes served before the stall.</param>
    /// <param name="stalledWrites">Number of first writes that stall.</param>
    private sealed class StalledStream(byte[] prefix, int stalledWrites) : TestStream
    {
        /// <summary>Bytes of the prefix already served.</summary>
        private int served;
        /// <summary>Writes that completed.</summary>
        internal int Written;

        /// <inheritdoc />
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            if (served < prefix.Length) { int count = Math.Min(buffer.Length, prefix.Length - served); prefix.AsMemory(served, count).CopyTo(buffer); served += count; return count; }
            await Task.Delay(Timeout.Infinite, cancellationToken);
            return 0;
        }

        /// <inheritdoc />
        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
        {
            if (stalledWrites > 0) { stalledWrites--; await Task.Delay(Timeout.Infinite, cancellationToken); }
            Written++;
        }
    }

    /// <summary>Holds its first write until released and records how many writes overlap.</summary>
    private sealed class GatedStream : TestStream
    {
        /// <summary>Completes when the first write has entered the stream.</summary>
        internal readonly TaskCompletionSource Entered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        /// <summary>Releases the first write.</summary>
        internal readonly TaskCompletionSource Gate = new(TaskCreationOptions.RunContinuationsAsynchronously);
        /// <summary>Writes inside the stream now.</summary>
        private int active;
        /// <summary>Most writes ever inside the stream at once.</summary>
        internal int Peak;
        /// <summary>Writes that completed.</summary>
        internal int Writes;

        /// <inheritdoc />
        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
        {
            int now = Interlocked.Increment(ref active);
            InterlockedMax(now);
            try
            {
                if (Entered.TrySetResult()) await Gate.Task.WaitAsync(cancellationToken);
                Interlocked.Increment(ref Writes);
            }
            finally { Interlocked.Decrement(ref active); }
        }

        /// <summary>Raises the peak to a new concurrency level.</summary>
        /// <param name="value">Writes inside the stream now.</param>
        private void InterlockedMax(int value)
        {
            int seen;
            while (value > (seen = Volatile.Read(ref Peak)) && Interlocked.CompareExchange(ref Peak, value, seen) != seen) { }
        }
    }
}
