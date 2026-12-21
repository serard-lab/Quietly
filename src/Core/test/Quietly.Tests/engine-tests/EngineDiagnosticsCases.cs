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

    /// <summary>Plays one engine failure: "crash" leaves after a request arrived, "hang" never answers.</summary>
    /// <param name="mode">Failure to play.</param>
    internal static async Task<int> StubAsync(string mode)
    {
        await using Stream input = Console.OpenStandardInput(), output = Console.OpenStandardOutput(), error = Console.OpenStandardError();
        await error.WriteAsync("\r\nYou must install .NET.\r\n\r\n\tFramework: 'é'\n"u8.ToArray());
        await error.FlushAsync();
        if (mode == "hang") { await output.WriteAsync(new byte[] { 1 }); await output.FlushAsync(); await Task.Delay(TimeSpan.FromMinutes(5)); }
        await input.ReadExactlyAsync(new byte[8]);
        return FrameworkMissing;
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
            string message = Failure(engine, 0.2);
            Require(message.StartsWith("EngineCommunicationFailed: ", StringComparison.Ordinal) && message.EndsWith("CanceledException; stderr=You must install .NET. Framework: 'é'", StringComparison.Ordinal), "Unexpected deadline report: " + message);
            Require(process.WaitForExit(TimeSpan.FromSeconds(10)), "The silent engine survived");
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
    private static Process StartStub(string mode)
    {
        var start = new ProcessStartInfo(EngineCaseHost.FileName) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (string argument in EngineCaseHost.PrefixArguments) start.ArgumentList.Add(argument);
        start.ArgumentList.Add(StubArgument); start.ArgumentList.Add(mode);
        return Process.Start(start)!;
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
