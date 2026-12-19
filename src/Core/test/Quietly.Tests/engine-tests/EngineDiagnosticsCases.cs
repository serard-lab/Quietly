using System.Collections;
using System.Diagnostics;
using System.Reflection;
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
        string host = Environment.ProcessPath!;
        var start = new ProcessStartInfo(host) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
        if (Path.GetFileNameWithoutExtension(host).Equals("dotnet", StringComparison.OrdinalIgnoreCase)) start.ArgumentList.Add(Assembly.GetExecutingAssembly().Location);
        start.ArgumentList.Add(StubArgument); start.ArgumentList.Add(mode);
        return Process.Start(start)!;
    }

    private static void Require(bool condition, string message) { if (!condition) throw new Exception(message); }
}
