using System.Collections;
using System.Diagnostics;
using System.Text;
using Quietly;

/// <summary>Independent assertions for the exit code and diagnostics reported when the isolated engine is lost.</summary>
internal static class EngineDiagnosticsCases
{
    /// <summary>Argument that turns this assembly into a stand-in engine.</summary>
    internal const string StubArgument = "--engine-stub";
    /// <summary>Exit code of the .NET host when the required framework is missing.</summary>
    private const int FrameworkMissing = unchecked((int)0x80008096);
    /// <summary>Exit code of a stub that outlived its lifetime.</summary>
    private const int StubExpired = 124;
    /// <summary>Longest life of a stub child, far longer than any case that uses one.</summary>
    /// <remarks>
    /// A child inherits the inheritable handles of the test host. A mutant that leaves one running, for example with its
    /// input never closed, would otherwise hold them and keep the mutation run from ending after its case failed.
    /// </remarks>
    private static readonly TimeSpan StubLifetime = TimeSpan.FromSeconds(30);

    /// <summary>Plays one engine failure: "crash" leaves after a request arrived, "hang" never answers, "exit" ends by
    /// itself half a second after its ready byte, "tree" hangs over a "marker" child that writes a file a second later.
    /// For the channel cases, "echo" reports its input, environment, directory and arguments as JSON on stdout, writes "err" on
    /// stderr and exits with 7; "env" does the same without reading its input. "console" writes whether it has a console window,
    /// "size" reads one line and then writes its terminal size, and "announced" is "tree" that writes "ready" as text.</summary>
    /// <param name="mode">Failure to play.</param>
    /// <param name="rest">Marker file of the "tree" and "marker" modes, or the arguments reported by "echo" and "env".</param>
    internal static async Task<int> StubAsync(string mode, string[] rest)
    {
        _ = Task.Delay(StubLifetime).ContinueWith(_ => Environment.Exit(StubExpired), TaskScheduler.Default);
        string? path = rest.FirstOrDefault();
        if (mode is "echo" or "env")
        {
            string received = mode == "echo" ? await Console.In.ReadToEndAsync() : "";
            Console.Out.Write(System.Text.Json.JsonSerializer.Serialize(new
            {
                Input = received, Set = Environment.GetEnvironmentVariable("QUIET_CHANNEL_SET"), Drop = Environment.GetEnvironmentVariable("QUIET_CHANNEL_DROP"),
                Tracking = Environment.GetEnvironmentVariable("QUIETCLI_TRACKING"), Recall = Environment.GetEnvironmentVariable("QUIETCLI_RECALL"),
                Directory = Environment.CurrentDirectory, Arguments = rest,
            }));
            Console.Out.Flush();
            Console.Error.Write("err");
            Console.Error.Flush();
            return 7;
        }
        if (mode == "console") { Console.Out.Write(OperatingSystem.IsWindows() && ConsoleWindow() != IntPtr.Zero ? "window" : "hidden"); Console.Out.Flush(); return 0; }
        if (mode == "size") { Console.In.ReadLine(); Console.Out.Write($"size={Console.WindowWidth}x{Console.WindowHeight};"); Console.Out.Flush(); return 0; }
        if (mode == "announced")
        {
            using Process child = Process.Start(Start("marker", path))!;
            Console.Out.Write("ready"); Console.Out.Flush();
            await Task.Delay(TimeSpan.FromMinutes(5)); return 0;
        }
        if (mode == "marker") { await Task.Delay(TimeSpan.FromSeconds(1)); await File.WriteAllTextAsync(path!, "alive"); return 0; }
        if (mode == "exit") { await Ready(); await Task.Delay(TimeSpan.FromMilliseconds(500)); return 3; }
        if (mode == "tree")
        {
            using Process child = Process.Start(Start("marker", path))!;
            await Ready(); await Task.Delay(TimeSpan.FromMinutes(5)); return 0;
        }
        await using Stream input = Console.OpenStandardInput(), output = Console.OpenStandardOutput(), error = Console.OpenStandardError();
        await error.WriteAsync("\r\nYou must install .NET.\r\n\r\n\tFramework: 'é'\n"u8.ToArray());
        await error.FlushAsync();
        if (mode == "hang") { await output.WriteAsync(new byte[] { 1 }); await output.FlushAsync(); await Task.Delay(TimeSpan.FromMinutes(5)); }
        await input.ReadExactlyAsync(new byte[8]);
        return FrameworkMissing;
    }

    /// <summary>The console window of this process, or zero when it has none.</summary>
    [System.Runtime.InteropServices.DllImport("kernel32.dll", EntryPoint = "GetConsoleWindow")]
    private static extern IntPtr ConsoleWindow();

    /// <summary>Writes the ready byte that a case waits for before it reports a failure.</summary>
    private static async Task Ready()
    {
        await using Stream output = Console.OpenStandardOutput();
        await output.WriteAsync(new byte[] { 1 }); await output.FlushAsync();
    }

    /// <summary>Runs the cases with short-lived children of this assembly and in-memory streams.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("a crashed engine reports its exit code and diagnostics on one line", () =>
        {
            using Process process = StartStub("crash");
            string code = OperatingSystem.IsWindows() ? "0x80008096" : "150";
            string message = Failure(Connect(process), 30);
            Require(message == "EngineCommunicationFailed: EndOfStreamException; exit=" + code + "; stderr=You must install .NET. Framework: 'é'", "Unexpected crash report: " + message);
            return Task.CompletedTask;
        });
        await run("a silent engine is killed and never reports the exit code of that kill", async () =>
        {
            using Process process = StartStub("hang");
            EngineConnection engine = Connect(process);
            // The ready byte follows the diagnostics, so the deadline cannot race with the child start.
            await engine.Output!.ReadExactlyAsync(new byte[1]);
            try
            {
                string message = Failure(engine, 0.2);
                Require(message.StartsWith("EngineCommunicationFailed: ", StringComparison.Ordinal) && message.EndsWith("CanceledException; stderr=You must install .NET. Framework: 'é'", StringComparison.Ordinal), "Unexpected deadline report: " + message);
                // The kill is synchronous: a short bound fails a missing kill fast instead of waiting for a timeout.
                Require(process.WaitForExit(TimeSpan.FromSeconds(2)), "The silent engine survived");
            }
            finally { Stop(process); }
        });
        await run("only a closed pipe waits for the engine to end by itself", async () =>
        {
            foreach (var (failure, expected) in new (Exception, string)[] { (new IOException("closed"), "; exit=3"), (new TimeoutException(), "") })
            {
                using Process process = StartStub("exit");
                try
                {
                    await process.StandardOutput.BaseStream.ReadExactlyAsync(new byte[1]);
                    string detail = EngineDiagnostics.Describe(process, null, failure);
                    Require(detail == expected, $"A {failure.GetType().Name} reported '{detail}' instead of '{expected}'");
                    Require(process.WaitForExit(TimeSpan.FromSeconds(2)), "The engine survived its report");
                }
                finally { Stop(process); }
            }
        });
        await run("a lost engine is killed with the processes it started", async () =>
        {
            string marker = Path.Combine(Path.GetTempPath(), "quiet-engine-tree-" + Guid.NewGuid().ToString("N"));
            using Process process = StartStub("tree", marker);
            try
            {
                await process.StandardOutput.BaseStream.ReadExactlyAsync(new byte[1]);
                Require(EngineDiagnostics.Describe(process, null, new TimeoutException()) == "", "A killed engine reported an exit");
                // The child writes its marker one second after it started, unless the kill took it too.
                await Task.Delay(TimeSpan.FromSeconds(2));
                Require(!File.Exists(marker), "The engine's child outlived the kill");
            }
            finally { Stop(process); File.Delete(marker); }
        });
        await run("engine diagnostics keep only the last bytes and never a split character", () =>
        {
            // 10 001 bytes: the retained 4096 start inside a two-byte character.
            byte[] source = Encoding.UTF8.GetBytes(new string('é', 5000) + "x");
            for (int seed = 0; seed < 20; seed++)
            {
                string text = Detail(new ProtocolClientCases.FragmentedStream(source, new Random(seed)));
                Require(text == "; stderr=" + new string('é', 2047) + "x", $"Unexpected tail of {text.Length} characters: seed={seed}");
            }
            string exact = Detail(new MemoryStream(Encoding.UTF8.GetBytes(new string('a', 4096))));
            Require(exact == "; stderr=" + new string('a', 4096), "A tail that fits was cut");
            // Only a dropped prefix splits a character: a stream that starts with a stray continuation byte keeps it.
            Require(Detail(new MemoryStream([0x80, (byte)'a'])) == "; stderr=\uFFFDa", "A complete stream lost its first byte");
            Require(Detail(new MemoryStream(Enumerable.Repeat((byte)0x80, 5000).ToArray())) == "", "A tail of continuation bytes only was not skipped whole");
            Require(Detail(new MemoryStream([.. Enumerable.Repeat((byte)'b', 4095), 0x80, 0x80, (byte)'c'])) == "; stderr=" + new string('b', 4093) + "\uFFFD\uFFFDc", "Continuation bytes after the first character were skipped");
            return Task.CompletedTask;
        });
        await run("the diagnostics pump never resumes on the caller's synchronization context", () =>
        {
            // A host thread may own a context that runs nothing while it waits for the report: the pump must not need it.
            SynchronizationContext? previous = SynchronizationContext.Current;
            EngineDiagnostics diagnostics;
            SynchronizationContext.SetSynchronizationContext(new DeadContext());
            try { diagnostics = new EngineDiagnostics(new LateStream("late"u8.ToArray())); }
            finally { SynchronizationContext.SetSynchronizationContext(previous); }
            string detail = EngineDiagnostics.Describe(null, diagnostics, new EndOfStreamException());
            Require(detail == "; stderr=late", "The pump waited for the caller's context: '" + detail + "'");
            return Task.CompletedTask;
        });
        await run("exit codes are decimal for a Unix status and hexadecimal otherwise", () =>
        {
            foreach (var (code, text) in new[] { (0, "0"), (1, "1"), (255, "255"), (256, "0x00000100"), (-1, "0xFFFFFFFF"), (FrameworkMissing, "0x80008096"), (int.MinValue, "0x80000000") })
                Require(EngineDiagnostics.FormatExitCode(code) == text, $"Exit code {code} was written {EngineDiagnostics.FormatExitCode(code)}");
            return Task.CompletedTask;
        });
        await run("a diagnostics stream that ends in a transport error keeps its tail and ends the pump cleanly", () =>
        {
            foreach (Exception failure in new Exception[] { new IOException("broken"), new ObjectDisposedException("stderr"), new OperationCanceledException() })
            {
                var diagnostics = new EngineDiagnostics(new FailingStream("partial"u8.ToArray(), failure));
                Require(EngineDiagnostics.Describe(null, diagnostics, new EndOfStreamException()) == "; stderr=partial", "The tail read before a " + failure.GetType().Name + " was lost");
                Require(Pump(diagnostics).IsCompletedSuccessfully, "A " + failure.GetType().Name + " escaped the pump");
            }
            var unexpected = new EngineDiagnostics(new FailingStream("partial"u8.ToArray(), new InvalidOperationException("bug")));
            Require(EngineDiagnostics.Describe(null, unexpected, new EndOfStreamException()) == "; stderr=partial" && Pump(unexpected).IsFaulted, "An unexpected pump failure was swallowed");
            return Task.CompletedTask;
        });
        await run("missing or blank diagnostics leave the transport error unchanged", () =>
        {
            Require(EngineDiagnostics.Describe(null, null, new EndOfStreamException()) == "", "A detail was invented");
            Require(Detail(new MemoryStream(" \r\n\t\0"u8.ToArray())) == "", "Blank diagnostics were reported");
            var disposed = new Process(); disposed.Dispose();
            Require(EngineDiagnostics.Describe(disposed, null, new EndOfStreamException()) == "", "A disposed process reported an exit");
            string message = Failure(new EngineConnection { Mode = "Process", Input = new MemoryStream(), Output = new MemoryStream() }, 5);
            Require(message == "EngineCommunicationFailed: EndOfStreamException", "Unexpected bare report: " + message);
            return Task.CompletedTask;
        });
    }

    /// <summary>Stops a stand-in engine that a failed case left running.</summary>
    private static void Stop(Process process)
    {
        try { if (!process.HasExited) process.Kill(true); } catch (InvalidOperationException) { }
    }

    /// <summary>Describes a closed transport that has diagnostics but no process.</summary>
    private static string Detail(Stream source) => EngineDiagnostics.Describe(null, new EngineDiagnostics(source), new EndOfStreamException());

    /// <summary>Sends one request that must fail and returns the reported message.</summary>
    private static string Failure(EngineConnection engine, double timeoutSeconds)
    {
        try { EngineClient.Send(engine, new Hashtable { ["Action"] = "hello" }, [], timeoutSeconds); }
        catch (IOException error) { Require(engine.Broken, "The failed session stayed usable"); return error.Message; }
        throw new Exception("The lost engine answered");
    }

    /// <summary>Connects a child exactly as the module does.</summary>
    private static EngineConnection Connect(Process process) => new()
    {
        Mode = "Process", Process = process, Input = process.StandardInput.BaseStream, Output = process.StandardOutput.BaseStream,
        Diagnostics = new EngineDiagnostics(process.StandardError.BaseStream)
    };

    /// <summary>Starts this assembly as a stand-in engine.</summary>
    private static Process StartStub(string mode, string? path = null) => Process.Start(Start(mode, path))!;

    /// <summary>Start information of a stand-in engine with redirected streams.</summary>
    private static ProcessStartInfo Start(string mode, string? path)
    {
        var start = new ProcessStartInfo(EngineCaseHost.FileName) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (string argument in EngineCaseHost.PrefixArguments) start.ArgumentList.Add(argument);
        start.ArgumentList.Add(StubArgument); start.ArgumentList.Add(mode);
        if (path != null) start.ArgumentList.Add(path);
        return start;
    }

    private static void Require(bool condition, string message) { if (!condition) throw new Exception(message); }

    /// <summary>Observes the drain task, which only its outcome distinguishes, without a timing assertion.</summary>
    /// <param name="diagnostics">Diagnostics whose stream has ended.</param>
    private static Task Pump(EngineDiagnostics diagnostics)
    {
        var pump = (Task)typeof(EngineDiagnostics).GetField("pump", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.GetValue(diagnostics)!;
        _ = Task.WaitAny([pump], TimeSpan.FromSeconds(5));
        return pump;
    }

    /// <summary>A synchronization context that drops every continuation posted to it.</summary>
    private sealed class DeadContext : SynchronizationContext
    {
        /// <inheritdoc />
        public override void Post(SendOrPostCallback d, object? state) { }
    }

    /// <summary>Completes its only read asynchronously, after a short delay, then ends.</summary>
    /// <param name="bytes">Bytes of the only read.</param>
    private sealed class LateStream(byte[] bytes) : Stream
    {
        /// <summary>Whether the bytes were already read.</summary>
        private bool served;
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
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        /// <inheritdoc />
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            await Task.Delay(50, cancellationToken).ConfigureAwait(false);
            if (served) return 0;
            served = true; bytes.CopyTo(buffer); return bytes.Length;
        }
        /// <inheritdoc />
        public override void Flush() { }
        /// <inheritdoc />
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void SetLength(long value) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    /// <summary>Returns its bytes, then fails every later read with the given exception.</summary>
    /// <param name="bytes">Bytes read before the failure.</param>
    /// <param name="failure">Exception of the read after them.</param>
    private sealed class FailingStream(byte[] bytes, Exception failure) : Stream
    {
        /// <summary>Whether the bytes were already read.</summary>
        private bool served;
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
        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));
        /// <inheritdoc />
        public override int Read(Span<byte> buffer)
        {
            if (served) throw failure;
            served = true; bytes.CopyTo(buffer); return bytes.Length;
        }
        /// <inheritdoc />
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => ValueTask.FromResult(Read(buffer.Span));
        /// <inheritdoc />
        public override void Flush() { }
        /// <inheritdoc />
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void SetLength(long value) => throw new NotSupportedException();
        /// <inheritdoc />
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
