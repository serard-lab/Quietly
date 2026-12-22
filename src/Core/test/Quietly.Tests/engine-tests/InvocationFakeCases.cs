using System.Text.Json;
using Quietly;

/// <summary>The owned invocation over scripted process channels: late starts, failing streams, unknown exits, input backpressure and disposal.</summary>
internal static class InvocationFakeCases
{
    /// <summary>Bound of every wait, so a lost completion fails the case instead of hanging it.</summary>
    private static readonly TimeSpan Bound = TimeSpan.FromSeconds(30);

    /// <summary>Registers the cases; none starts an operating-system process.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("an invocation created after its start deadline kills and releases the process", async () =>
        {
            var process = new ScriptedProcess();
            var late = new LateFactory(process, TimeSpan.FromMilliseconds(300));
            try { await Invocation.StartAsync(Request(timeoutSeconds: 0.05), late); throw new Exception("A late start was accepted"); }
            catch (OperationCanceledException) { }
            Require(process.Kills == 1 && process.Disposed, $"A late process was kept: kills={process.Kills} disposed={process.Disposed}");
        });

        await run("an invocation reports a failing output stream, an unknown exit code, a failed input write and a terminal it cannot resize", async () =>
        {
            await using (var failing = await Invocation.StartAsync(Request(), new Factory(new ScriptedProcess { Output = new FailingStream() })))
            {
                var snapshot = await DrainAsync(failing);
                Require(Text(snapshot, "Error") == "IOException" && Text(snapshot, "Outcome") == "Failed", "A failing output: " + snapshot);
            }
            await using (var unknown = await Invocation.StartAsync(Request(), new Factory(new ScriptedProcess { ExitCode = null })))
            {
                var snapshot = await DrainAsync(unknown);
                Require(snapshot.GetProperty("ExitCode").ValueKind == JsonValueKind.Null && Text(snapshot, "EffectStatus") == "Unknown" && Text(snapshot, "Outcome") == "Failed", "An unknown exit: " + snapshot);
            }
            var broken = new ScriptedProcess { Input = new FailingStream(), Wait = new TaskCompletionSource() };
            await using (var writing = await Invocation.StartAsync(Request(keepInputOpen: true), new Factory(broken)))
            {
                Require(writing.TryWrite([1]), "The first block was refused");
                for (var deadline = DateTime.UtcNow + Bound; !writing.InputClosed; await Task.Delay(10))
                    Require(DateTime.UtcNow < deadline, "A failed write did not close the input");
                Require(Text(JsonSerializer.SerializeToElement(writing.Snapshot()), "Error") == "InputWriteFailed", "A failed write was not reported");
                try { writing.Resize(80, 24); throw new Exception("A terminal without resize was resized"); }
                catch (InvalidOperationException error) when (error.Message == "TerminalResizeUnavailable") { }
                broken.Wait.SetResult();
            }
        });

        await run("an invocation ignores an exit request after the process ended and kills twice when disposal must interrupt its wait", async () =>
        {
            var ended = new ScriptedProcess { HasExited = true, Wait = new TaskCompletionSource() };
            await using (var exited = await Invocation.StartAsync(Request(), new Factory(ended)))
            {
                exited.Exit(5);
                Require(ended.Kills == 0 && JsonSerializer.SerializeToElement(exited.Snapshot()).GetProperty("RequestedExitCode").ValueKind == JsonValueKind.Null, "An ended process was asked to exit");
            }
            // Kill does not end this wait; only the disconnection does, so the run kills once more.
            var stubborn = new ScriptedProcess { Wait = new TaskCompletionSource() };
            var invocation = await Invocation.StartAsync(Request(), new Factory(stubborn));
            await invocation.DisposeAsync().AsTask().WaitAsync(Bound);
            Require(stubborn.Kills == 2 && stubborn.Disposed, $"Disposal kills={stubborn.Kills} disposed={stubborn.Disposed}");
            var refusing = new ScriptedProcess { KillFailure = true };
            await (await Invocation.StartAsync(Request(), new Factory(refusing))).DisposeAsync().AsTask().WaitAsync(Bound);
            Require(refusing.Disposed, "A process that refused to die was not released");
        });

        await run("an invocation ignores an exit request after a cancellation, refuses to resize a plain channel and survives a failing wait", async () =>
        {
            var held = new ScriptedProcess { Wait = new TaskCompletionSource() };
            await using (var cancelled = await Invocation.StartAsync(Request(), new Factory(held)))
            {
                cancelled.Cancel();
                cancelled.Exit(3);
                var snapshot = JsonSerializer.SerializeToElement(cancelled.Snapshot());
                Require(snapshot.GetProperty("RequestedExitCode").ValueKind == JsonValueKind.Null && held.Kills == 1, "An exit followed a cancellation: " + snapshot);
                try { cancelled.Resize(80, 24); throw new Exception("A resize reached a channel that only resizes on request"); }
                catch (InvalidOperationException error) when (error.Message == "TerminalResizeUnavailable") { }
            }
            var plain = new PlainProcess(new ScriptedProcess { Wait = new TaskCompletionSource() });
            await using (var piped = await Invocation.StartAsync(Request(), new Factory(plain)))
            {
                try { piped.Resize(80, 24); throw new Exception("A channel without a terminal was resized"); }
                catch (InvalidOperationException error) when (error.Message == "TerminalResizeUnavailable") { }
            }
            var faulted = new TaskCompletionSource();
            faulted.SetException(new IOException("WaitFailed"));
            var failing = new ScriptedProcess { Wait = faulted };
            var invocation = await Invocation.StartAsync(Request(), new Factory(failing));
            for (var deadline = DateTime.UtcNow + Bound; !invocation.IsCompleted; await Task.Delay(10))
                Require(DateTime.UtcNow < deadline, "A failing wait never completed the invocation");
            await invocation.DisposeAsync().AsTask().WaitAsync(Bound);
            Require(failing.Disposed && JsonSerializer.SerializeToElement(invocation.Snapshot()).GetProperty("ExitCode").ValueKind == JsonValueKind.Null, "A failing wait left the process or an exit code");
        });

        await run("a backpressured read waits for output, for room or for a closed input, whichever comes first", async () =>
        {
            foreach (string outcome in new[] { "output", "room", "closed" })
            {
                var output = new GateStream();
                var input = new GateStream();
                var process = new ScriptedProcess { Output = output, Input = input, Wait = new TaskCompletionSource() };
                await using var invocation = await Invocation.StartAsync(Request(keepInputOpen: true), new Factory(process));
                int accepted = 0;
                while (invocation.TryWrite([1]) && accepted < 1024) accepted++;
                // The writer takes its first block asynchronously; refill once it is held at the gate.
                await Task.Delay(200);
                while (invocation.TryWrite([1]) && accepted < 1024) accepted++;
                Require(accepted is > 0 and < 1024, outcome + ": the input never filled");
                if (outcome == "closed") invocation.CompleteInput();
                Task<OutputBlock?> next = invocation.NextAsync();
                if (outcome == "output") output.Open.TrySetResult();
                if (outcome == "room") input.Open.TrySetResult();
                OutputBlock? block = await next.WaitAsync(Bound);
                Require(outcome == "output" ? block is { Stream: "stdout" } : block is null, outcome + ": " + block?.Stream);
                output.Open.TrySetResult(); input.Open.TrySetResult(); process.Wait.SetResult();
            }
        });
    }

    /// <summary>A pipe request with a short drain bound.</summary>
    private static InvocationRequest Request(double timeoutSeconds = 30, bool keepInputOpen = false) =>
        new("fake", "not-executed", [], Path.GetTempPath(), new System.Collections.Hashtable(), "Pipe", 80, 24, timeoutSeconds, 0.2, 1024, [0], keepInputOpen, null);

    /// <summary>Reads until the invocation completed and returns its last snapshot.</summary>
    private static async Task<JsonElement> DrainAsync(Invocation invocation)
    {
        var deadline = DateTime.UtcNow + Bound;
        while (!invocation.IsCompleted) { await invocation.NextAsync(); Require(DateTime.UtcNow < deadline, "The invocation never completed"); }
        while (await invocation.NextAsync() is not null) { }
        return JsonSerializer.SerializeToElement(invocation.Snapshot());
    }

    /// <summary>One snapshot field as text.</summary>
    private static string Text(JsonElement snapshot, string name) => snapshot.GetProperty(name).ToString();

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }

    /// <summary>Hands out one prepared process.</summary>
    private sealed class Factory(IProcessChannel process) : IProcessChannelFactory
    {
        /// <inheritdoc />
        public ValueTask<IProcessChannel> CreateAsync(InvocationRequest request, CancellationToken token) => ValueTask.FromResult(process);
    }

    /// <summary>Hands out one process after a delay that ignores the start deadline.</summary>
    private sealed class LateFactory(IProcessChannel process, TimeSpan delay) : IProcessChannelFactory
    {
        /// <inheritdoc />
        public async ValueTask<IProcessChannel> CreateAsync(InvocationRequest request, CancellationToken token) { await Task.Delay(delay, CancellationToken.None); return process; }
    }

    /// <summary>A process whose streams, exit, wait and kill a case chooses.</summary>
    private sealed class ScriptedProcess : IProcessChannel, ITerminalChannel
    {
        /// <summary>Native input.</summary>
        public Stream Input { get; init; } = new MemoryStream();
        /// <summary>Native output; empty by default.</summary>
        public Stream Output { get; init; } = new MemoryStream();
        /// <summary>No error stream.</summary>
        public Stream Error => Stream.Null;
        /// <summary>No operating-system process.</summary>
        public int Id => 0;
        /// <summary>Exit code once the wait ends.</summary>
        public int? ExitCode { get; init; } = 0;
        /// <summary>Whether the process already ended.</summary>
        public bool HasExited { get; init; }
        /// <summary>Holds the wait open until set; null completes it at once.</summary>
        public TaskCompletionSource? Wait { get; init; }
        /// <summary>Kill throws instead of ending the process.</summary>
        public bool KillFailure { get; init; }
        /// <summary>Number of kill requests.</summary>
        public int Kills;
        /// <summary>Whether the process was released.</summary>
        public bool Disposed;
        /// <summary>Never resizable, although it is a terminal-capable channel.</summary>
        public bool SupportsResize => false;

        /// <inheritdoc />
        public Task WaitAsync(CancellationToken token) => Wait is null ? Task.CompletedTask : Wait.Task.WaitAsync(token);
        /// <inheritdoc />
        public void CloseInput() { }
        /// <inheritdoc />
        public void Kill() { Interlocked.Increment(ref Kills); if (KillFailure) throw new InvalidOperationException("KillRefused"); }
        /// <inheritdoc />
        public void Resize(int columns, int rows) => throw new NotSupportedException();
        /// <inheritdoc />
        public void Dispose() => Disposed = true;
    }

    /// <summary>A process channel with no terminal capability at all.</summary>
    private sealed class PlainProcess(ScriptedProcess inner) : IProcessChannel
    {
        /// <inheritdoc />
        public Stream Input => inner.Input;
        /// <inheritdoc />
        public Stream Output => inner.Output;
        /// <inheritdoc />
        public Stream Error => inner.Error;
        /// <inheritdoc />
        public int Id => inner.Id;
        /// <inheritdoc />
        public int? ExitCode => inner.ExitCode;
        /// <inheritdoc />
        public bool HasExited => inner.HasExited;
        /// <inheritdoc />
        public Task WaitAsync(CancellationToken token) => inner.WaitAsync(token);
        /// <inheritdoc />
        public void CloseInput() => inner.CloseInput();
        /// <inheritdoc />
        public void Kill() => inner.Kill();
        /// <inheritdoc />
        public void Dispose() => inner.Dispose();
    }

    /// <summary>A stream that fails every read and write.</summary>
    private sealed class FailingStream : Stream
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
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => ValueTask.FromException<int>(new IOException("ReadFailed"));
        /// <inheritdoc />
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) => ValueTask.FromException(new IOException("WriteFailed"));
        /// <inheritdoc />
        public override int Read(byte[] buffer, int offset, int count) => throw new IOException("ReadFailed");
        /// <inheritdoc />
        public override void Write(byte[] buffer, int offset, int count) => throw new IOException("WriteFailed");
        /// <inheritdoc />
        public override void Flush() { }
        /// <inheritdoc />
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void SetLength(long value) => throw new NotSupportedException();
    }

    /// <summary>A stream whose first read and every write wait for its gate; after one byte, reads wait for cancellation.</summary>
    private sealed class GateStream : Stream
    {
        /// <summary>Opens the stream.</summary>
        public TaskCompletionSource Open { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        /// <summary>Reads served so far.</summary>
        private int reads;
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
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            await Open.Task.WaitAsync(cancellationToken);
            if (Interlocked.Increment(ref reads) > 1) await Task.Delay(Timeout.Infinite, cancellationToken);
            buffer.Span[0] = 1;
            return 1;
        }
        /// <inheritdoc />
        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) => await Open.Task.WaitAsync(cancellationToken);
        /// <inheritdoc />
        public override Task FlushAsync(CancellationToken cancellationToken) => Task.CompletedTask;
        /// <inheritdoc />
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void Flush() { }
        /// <inheritdoc />
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void SetLength(long value) => throw new NotSupportedException();
    }
}
