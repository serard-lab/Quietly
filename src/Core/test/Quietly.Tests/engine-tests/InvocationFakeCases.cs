using System.Diagnostics;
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
                var waited = Stopwatch.StartNew();
                Task<OutputBlock?> next = invocation.NextAsync();
                if (outcome == "output") output.Open.TrySetResult();
                if (outcome == "room") input.Open.TrySetResult();
                OutputBlock? block = await next.WaitAsync(Bound);
                Require(outcome == "output" ? block is { Stream: "stdout" } : block is null, outcome + ": " + block?.Stream);
                // A closed input is not room, so the read keeps its whole 100 ms output wait.
                if (outcome == "closed") Require(waited.ElapsedMilliseconds >= 50, "A closed input ended the output wait early: " + waited.ElapsedMilliseconds);
                if (outcome == "room")
                {
                    // Reported room clears the backpressure, so the next read waits for output again.
                    waited.Restart();
                    Require(await invocation.NextAsync().WaitAsync(Bound) is null && waited.ElapsedMilliseconds >= 50, "A read after reported room skipped its output wait: " + waited.ElapsedMilliseconds);
                }
                output.Open.TrySetResult(); input.Open.TrySetResult(); process.Wait.SetResult();
            }
        });

        await run("an invocation reports a running state, then its effect, its transport counters and a stopped clock once finalized", async () =>
        {
            var held = new ScriptedProcess { Output = new MemoryStream([1, 2, 3]), Wait = new TaskCompletionSource() };
            await using (var pipe = await Invocation.StartAsync(Request(), new Factory(held)))
            {
                var running = Snap(pipe);
                Require(Text(running, "State") == "Running" && !running.GetProperty("SourceComplete").GetBoolean() && Text(running, "EffectStatus") == "Unknown", "A running snapshot: " + running);
                held.Wait.SetResult();
                var done = await DrainAsync(pipe);
                Require(Text(done, "State") == "Finalized" && done.GetProperty("SourceComplete").GetBoolean() && Text(done, "EffectStatus") == "Executed" && Text(done, "Outcome") == "Success", "A finalized snapshot: " + done);
                Require(done.GetProperty("StdoutBytesRead").GetInt64() == 3 && done.GetProperty("TerminalBytesRead").ValueKind == JsonValueKind.Null, "Pipe counters: " + done);
                double elapsed = done.GetProperty("ElapsedMs").GetDouble();
                await Task.Delay(50);
                Require(Snap(pipe).GetProperty("ElapsedMs").GetDouble() == elapsed, "The clock kept running after completion");
                // A completed output ends each read at once instead of waiting 100 ms for a block that cannot come.
                var reads = Stopwatch.StartNew();
                for (int index = 0; index < 10; index++) Require(await pipe.NextAsync() is null, "A drained invocation produced a block");
                Require(reads.ElapsedMilliseconds < 500, "Reads after completion waited: " + reads.ElapsedMilliseconds);
            }
            await using (var terminal = await Invocation.StartAsync(Request(transport: "Pty"), new Factory(new ScriptedProcess { Output = new MemoryStream([1, 2]) })))
            {
                OutputBlock? block = null;
                for (var deadline = DateTime.UtcNow + Bound; block is null; block = await terminal.NextAsync())
                    Require(DateTime.UtcNow < deadline, "A terminal produced no block");
                var snapshot = await DrainAsync(terminal);
                Require(block.Stream == "terminal" && snapshot.GetProperty("TerminalBytesRead").GetInt64() == 2 && snapshot.GetProperty("StdoutBytesRead").ValueKind == JsonValueKind.Null && snapshot.GetProperty("StderrBytesRead").ValueKind == JsonValueKind.Null, "Terminal counters: " + snapshot);
            }
        });

        await run("an invocation keeps its first exit request, resizes a resizable terminal and fails an unknown exit outside its success codes", async () =>
        {
            var held = new ScriptedProcess { Wait = new TaskCompletionSource(), Resizable = true };
            await using (var exiting = await Invocation.StartAsync(Request(), new Factory(held)))
            {
                exiting.Exit(3);
                exiting.Exit(5);
                Require(held.Kills == 1 && Snap(exiting).GetProperty("RequestedExitCode").GetInt32() == 3, $"A second exit request was applied: kills={held.Kills}");
                exiting.Resize(100, 30);
                Require(held.Resized == (100, 30), "A resizable terminal was not resized: " + held.Resized);
                held.Wait.SetResult();
            }
            await using (var unknown = await Invocation.StartAsync(Request(successCodes: [1]), new Factory(new ScriptedProcess { ExitCode = null })))
            {
                var snapshot = await DrainAsync(unknown);
                Require(Text(snapshot, "Outcome") == "Failed", "An unknown exit matched a success code: " + snapshot);
            }
        });

        await run("an invocation counts its run deadline from the start request and disarms it once the process exited", async () =>
        {
            var late = new ScriptedProcess { Wait = new TaskCompletionSource() };
            var started = Stopwatch.StartNew();
            await using (var invocation = await Invocation.StartAsync(Request(timeoutSeconds: 1.2), new LateFactory(late, TimeSpan.FromMilliseconds(600))))
            {
                while (Text(Snap(invocation), "Outcome") != "Timeout")
                {
                    Require(started.Elapsed < TimeSpan.FromSeconds(1.8), "The run deadline did not subtract the start time");
                    await Task.Delay(10);
                }
            }
            // The output ends after the deadline but within the drain bound: an exited process is not timed out, and its readers finish.
            await using (var draining = await Invocation.StartAsync(Request(timeoutSeconds: 0.3, drainSeconds: 5), new Factory(new ScriptedProcess { Output = new SlowStream(TimeSpan.FromMilliseconds(600)) })))
            {
                var snapshot = await DrainAsync(draining);
                Require(Text(snapshot, "Outcome") == "Success" && snapshot.GetProperty("Error").ValueKind == JsonValueKind.Null && snapshot.GetProperty("StdoutBytesRead").GetInt64() == 1, "A slow drain after exit: " + snapshot);
            }
        });

        await run("an invocation ends a blocked input writer at exit, refuses later input and records failures its readers and writer did not expect", async () =>
        {
            var gate = new GateStream();
            var blocked = new ScriptedProcess { Input = gate, Wait = new TaskCompletionSource() };
            await using (var invocation = await Invocation.StartAsync(Request(keepInputOpen: true, drainSeconds: 10), new Factory(blocked)))
            {
                Require(invocation.TryWrite([1]), "The first block was refused");
                await Task.Delay(100);
                var ended = Stopwatch.StartNew();
                blocked.Wait.SetResult();
                while (!invocation.IsCompleted)
                {
                    Require(ended.Elapsed < TimeSpan.FromSeconds(3), "A blocked writer held the completion until the drain deadline");
                    await Task.Delay(10);
                }
                Require(!invocation.TryWrite([2]), "Input was accepted after completion");
                gate.Open.TrySetResult();
            }
            await using (var reading = await Invocation.StartAsync(Request(), new Factory(new ScriptedProcess { Output = new FailingStream { Failure = () => new InvalidOperationException("ReadRefused") } })))
                Require(Text(await DrainAsync(reading), "Error") == "InvalidOperationException", "An unexpected read failure was not recorded");
            var refused = new FailingStream { Failure = () => new InvalidOperationException("WriteRefused") };
            var refusing = new ScriptedProcess { Input = refused, Wait = new TaskCompletionSource() };
            await using (var writing = await Invocation.StartAsync(Request(keepInputOpen: true), new Factory(refusing)))
            {
                Require(writing.TryWrite([1]), "The first block was refused");
                for (var deadline = DateTime.UtcNow + Bound; refused.Calls < 1; await Task.Delay(10))
                    Require(DateTime.UtcNow < deadline, "The writer never wrote");
                refusing.Wait.SetResult();
                Require(Text(await DrainAsync(writing), "Error") == "InvalidOperationException", "An unexpected write failure was not recorded");
            }
        });

        await run("an invocation feeds and flushes an input file, and its disposal waits for a run that is slow to stop", async () =>
        {
            string file = Path.Combine(Path.GetTempPath(), "quiet-invocation-input-" + Guid.NewGuid().ToString("N"));
            File.WriteAllBytes(file, [1, 2, 3]);
            try
            {
                var recording = new RecordingStream();
                var feeding = new ScriptedProcess { Input = recording, Wait = new TaskCompletionSource() };
                await using (var invocation = await Invocation.StartAsync(Request(inputPath: file), new Factory(feeding)))
                {
                    Require(invocation.InputClosed && !invocation.TryWrite([4]), "A file-fed invocation accepted input");
                    for (var deadline = DateTime.UtcNow + Bound; recording.Flushes < 1; await Task.Delay(10))
                        Require(DateTime.UtcNow < deadline, "A fed block was never flushed");
                    feeding.Wait.SetResult();
                    var snapshot = await DrainAsync(invocation);
                    Require(snapshot.GetProperty("StdinBytesWritten").GetInt64() == 3 && recording.ToArray().SequenceEqual(new byte[] { 1, 2, 3 }), "A fed file: " + snapshot);
                }
            }
            finally { File.Delete(file); }
            var slow = new ScriptedProcess { Wait = new TaskCompletionSource(), CancelDelay = TimeSpan.FromMilliseconds(300) };
            var stopping = await Invocation.StartAsync(Request(), new Factory(slow));
            await stopping.DisposeAsync().AsTask().WaitAsync(Bound);
            Require(stopping.IsCompleted && slow.Disposed, "Disposal returned before the run finished");
        });
    }

    /// <summary>A request, by default a pipe with a short drain bound that succeeds on exit code 0.</summary>
    /// <param name="timeoutSeconds">Run deadline.</param>
    /// <param name="keepInputOpen">Whether input stays open after the start.</param>
    /// <param name="drainSeconds">Post-exit drain bound.</param>
    /// <param name="transport">Pipe or Pty.</param>
    /// <param name="successCodes">Exit codes reported as success; [0] when null.</param>
    /// <param name="inputPath">File fed as input, or null.</param>
    private static InvocationRequest Request(double timeoutSeconds = 30, bool keepInputOpen = false, double drainSeconds = 0.2, string transport = "Pipe", int[]? successCodes = null, string? inputPath = null) =>
        new("fake", "not-executed", [], Path.GetTempPath(), new System.Collections.Hashtable(), transport, 80, 24, timeoutSeconds, drainSeconds, 1024, successCodes ?? [0], keepInputOpen, inputPath);

    /// <summary>The current snapshot as JSON.</summary>
    private static JsonElement Snap(Invocation invocation) => JsonSerializer.SerializeToElement(invocation.Snapshot());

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
        /// <summary>Whether the terminal accepts a resize; false by default, although it is a terminal-capable channel.</summary>
        public bool Resizable { get; init; }
        /// <summary>The last applied size.</summary>
        public (int Columns, int Rows)? Resized;
        /// <summary>Delay before a cancelled wait reports its cancellation.</summary>
        public TimeSpan CancelDelay { get; init; }
        /// <inheritdoc />
        public bool SupportsResize => Resizable;

        /// <inheritdoc />
        public async Task WaitAsync(CancellationToken token)
        {
            if (Wait is null) return;
            try { await Wait.Task.WaitAsync(token); }
            catch (OperationCanceledException) when (CancelDelay > TimeSpan.Zero) { await Task.Delay(CancelDelay, CancellationToken.None); throw; }
        }
        /// <inheritdoc />
        public void CloseInput() { }
        /// <inheritdoc />
        public void Kill() { Interlocked.Increment(ref Kills); if (KillFailure) throw new InvalidOperationException("KillRefused"); }
        /// <inheritdoc />
        public void Resize(int columns, int rows) { if (!Resizable) throw new NotSupportedException(); Resized = (columns, rows); }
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
        /// <summary>The failure to raise; an <see cref="IOException"/> when null.</summary>
        public Func<Exception>? Failure { get; init; }
        /// <summary>Number of failed reads and writes.</summary>
        public int Calls;
        /// <summary>Counts one call and returns its failure.</summary>
        /// <param name="message">Message of the default failure.</param>
        private Exception Fail(string message) { Interlocked.Increment(ref Calls); return Failure?.Invoke() ?? new IOException(message); }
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
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => ValueTask.FromException<int>(Fail("ReadFailed"));
        /// <inheritdoc />
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) => ValueTask.FromException(Fail("WriteFailed"));
        /// <inheritdoc />
        public override int Read(byte[] buffer, int offset, int count) => throw Fail("ReadFailed");
        /// <inheritdoc />
        public override void Write(byte[] buffer, int offset, int count) => throw Fail("WriteFailed");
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

    /// <summary>A stream that yields one byte after a delay, then its end.</summary>
    /// <param name="delay">Delay before the byte.</param>
    private sealed class SlowStream(TimeSpan delay) : Stream
    {
        /// <summary>Reads served so far.</summary>
        private int reads;
        /// <inheritdoc />
        public override bool CanRead => true;
        /// <inheritdoc />
        public override bool CanSeek => false;
        /// <inheritdoc />
        public override bool CanWrite => false;
        /// <inheritdoc />
        public override long Length => throw new NotSupportedException();
        /// <inheritdoc />
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        /// <inheritdoc />
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            if (Interlocked.Increment(ref reads) > 1) return 0;
            await Task.Delay(delay, cancellationToken);
            buffer.Span[0] = 1;
            return 1;
        }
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

    /// <summary>A memory stream that counts its asynchronous flushes.</summary>
    private sealed class RecordingStream : MemoryStream
    {
        /// <summary>Counter behind <see cref="Flushes"/>.</summary>
        private int flushes;
        /// <summary>Number of asynchronous flushes.</summary>
        public int Flushes => Volatile.Read(ref flushes);
        /// <inheritdoc />
        public override Task FlushAsync(CancellationToken cancellationToken) { Interlocked.Increment(ref flushes); return Task.CompletedTask; }
    }
}
