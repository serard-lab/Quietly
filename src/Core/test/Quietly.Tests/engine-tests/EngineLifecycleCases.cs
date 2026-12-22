using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using Quietly;

/// <summary>Engine start and stop in both modes, and the build identity checks against synthetic module roots.</summary>
internal static class EngineLifecycleCases
{
    /// <summary>Registers the cases; each one leaves the session on the real module root without an engine.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="moduleRoot">Core module root holding the built engine and the native resources.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, string moduleRoot)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quiet-lifecycle-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            await run("engine modes resolve Auto, keep explicit ones and refuse others; durations and running state read plainly", () =>
            {
                Require(EngineLifecycle.ResolveMode("Auto") == (Environment.Version.Major >= 10 ? "InProcess" : "Process"), "Auto resolved otherwise");
                Require(EngineLifecycle.ResolveMode("Process") == "Process" && EngineLifecycle.ResolveMode("InProcess") == "InProcess", "An explicit mode changed");
                foreach (string bad in new[] { "auto", "", "Thread" })
                {
                    try { EngineLifecycle.ResolveMode(bad); throw new Exception("A mode was accepted: " + bad); }
                    catch (InvalidOperationException error) when (error.Message == "InvalidEngineMode") { }
                }
                Require(EngineLifecycle.Seconds(new System.Management.Automation.PSObject(1.5)) == 1.5 && EngineLifecycle.Seconds(2) == 2 && EngineLifecycle.Seconds("0.25") == 0.25, "A duration changed");
                Require(!EngineLifecycle.IsRunning(null) && EngineLifecycle.IsRunning(new EngineConnection { Mode = "InProcess" }) && !EngineLifecycle.IsRunning(new EngineConnection { Mode = "Process" }), "Running state changed");
                Require(EngineLifecycle.ResolveMode("Auto", 9) == "Process" && EngineLifecycle.ResolveMode("Auto", 10) == "InProcess" && EngineLifecycle.ResolveMode("Process", 10) == "Process", "Auto ignored the runtime version");
                var start = new System.Diagnostics.ProcessStartInfo(EngineCaseHost.FileName) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
                foreach (string argument in EngineCaseHost.PrefixArguments.Append(EngineDiagnosticsCases.StubArgument).Append("exit")) start.ArgumentList.Add(argument);
                using (var ended = System.Diagnostics.Process.Start(start)!)
                {
                    ended.StandardOutput.ReadToEnd();
                    Require(ended.WaitForExit(30000), "The stub did not exit");
                    Require(!EngineLifecycle.IsRunning(new EngineConnection { Mode = "Process", Process = ended }), "An exited engine process counted as running");
                }
                // A process engine without a child is released without a shutdown exchange.
                QuietSession.Engine = new EngineConnection { Mode = "Process" };
                EngineLifecycle.Stop(1);
                Require(QuietSession.Engine is null, "A childless engine stayed registered");
                return Task.CompletedTask;
            });

            await run("engine executables are found on a quoted PATH entry with the platform extensions", () =>
            {
                string tools = Path.Combine(directory, "tools");
                Directory.CreateDirectory(tools);
                File.WriteAllText(Path.Combine(tools, OperatingSystem.IsWindows() ? "probe-tool.cmd" : "probe-tool"), "");
                string? path = Environment.GetEnvironmentVariable("PATH"), extensions = Environment.GetEnvironmentVariable("PATHEXT");
                try
                {
                    Environment.SetEnvironmentVariable("PATH", Path.Combine(directory, "absent") + Path.PathSeparator + "\"" + tools + "\"");
                    Environment.SetEnvironmentVariable("PATHEXT", null);
                    string? found = EngineLifecycle.FindOnPath("probe-tool");
                    string expected = Path.Combine(tools, OperatingSystem.IsWindows() ? "probe-tool.CMD" : "probe-tool");
                    Require(string.Equals(found, expected, OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal), "Found " + found);
                    Require(EngineLifecycle.FindOnPath("missing-probe-tool") is null, "A missing tool was found");
                    Environment.SetEnvironmentVariable("PATH", null);
                    Require(EngineLifecycle.FindOnPath("probe-tool") is null, "A tool was found without PATH");
                }
                finally { Environment.SetEnvironmentVariable("PATH", path); Environment.SetEnvironmentVariable("PATHEXT", extensions); }
                return Task.CompletedTask;
            });

            await run("the engine starts in process, says hello and stops once", async () =>
            {
                QuietSession.Initialize(moduleRoot);
                try
                {
                    var engine = EngineLifecycle.Start("InProcess", Path.Combine(directory, "inprocess.sqlite"), 30);
                    Require(QuietSession.Engine == engine && engine.Mode == "InProcess" && PropertyReader.Get(engine.Info, "ProtocolVersion") is 1, "The in-process engine did not start");
                    EngineLifecycle.Stop(30);
                    Require(QuietSession.Engine is null, "The engine stayed registered");
                    EngineLifecycle.Stop(30);
                }
                finally { await StopAsync(moduleRoot); }
            });

            await run("the engine starts as a verified process, says hello, shuts down on request and is killed once broken", async () =>
            {
                QuietSession.Initialize(moduleRoot);
                try
                {
                    var engine = EngineLifecycle.Start("Process", Path.Combine(directory, "process.sqlite"), 30);
                    var process = engine.Process!;
                    Require(QuietSession.Engine == engine && engine.Mode == "Process" && !process.HasExited && PropertyReader.Get(engine.Info, "ProtocolVersion") is 1, "The engine process did not start");
                    using var first = System.Diagnostics.Process.GetProcessById(process.Id);
                    EngineLifecycle.Stop(30);
                    Require(first.WaitForExit(10000), "The stopped engine process kept running");
                    Require(QuietSession.Engine is null, "The engine stayed registered");
                    var broken = EngineLifecycle.Start("Process", Path.Combine(directory, "process.sqlite"), 30);
                    using var watcher = System.Diagnostics.Process.GetProcessById(broken.Process!.Id);
                    broken.Broken = true;
                    EngineLifecycle.Stop(30);
                    Require(QuietSession.Engine is null, "A broken engine stayed registered");
                    Require(watcher.WaitForExit(10000), "A broken engine process kept running");
                }
                finally { await StopAsync(moduleRoot); }
            });

            await run("an engine process is refused for an undistributed runtime, a missing build or a build that is not verified", async () =>
            {
                string rid = RuntimeInformation.RuntimeIdentifier;
                bool windows = OperatingSystem.IsWindows();
                (string Label, Action<string> Arrange, string Code)[] refused =
                [
                    ("undistributed", root => Targets(root, "zz-test"), "RuntimeNotDistributed: " + rid),
                    ("not built", root => Targets(root, rid), "EngineNotBuilt: run scripts/Build-Workspace.ps1."),
                    ("no manifest", root => { Targets(root, rid); Binary(root, "QuietCli.Engine.dll"); }, "EngineBuildIdentityMissing"),
                    ("other runtime", root => Build(root, "zz-test", ("QuietCli.Engine.dll", "a"), ("QuietCli.Engine.exe", "b")), "EngineBuildRuntimeMismatch"),
                    ("no assembly", root => Build(root, rid, ("QuietCli.Engine.exe", "b")), "EngineBuildIdentityInvalid"),
                    ("two assemblies", root => Build(root, rid, ("QuietCli.Engine.dll", "a"), ("QuietCli.Engine.dll", "a"), ("QuietCli.Engine.exe", "b")), "EngineBuildIdentityInvalid"),
                    ("unsafe path", root => Build(root, rid, ("QuietCli.Engine.dll", "a"), ("QuietCli.Engine.exe", "b"), ("../escape.dll", "c")), "EngineBuildIdentityUnsafePath"),
                    ("missing binary", root => Build(root, rid, ("QuietCli.Engine.dll", "a"), ("QuietCli.Engine.exe", "b"), ("absent.dll", null)), "EngineBinaryIntegrityFailed"),
                    ("tampered binary", root => { Build(root, rid, ("QuietCli.Engine.dll", "a"), ("QuietCli.Engine.exe", "b")); Binary(root, "QuietCli.Engine.dll", "tampered"); }, "EngineBinaryIntegrityFailed"),
                ];
                if (windows) refused = [.. refused, ("no apphost", root => Build(root, rid, ("QuietCli.Engine.dll", "a")), "EngineApphostIdentityInvalid")];
                int index = 0;
                foreach (var (label, arrange, code) in refused)
                {
                    string root = FakeRoot(Path.Combine(directory, "fake-" + index++));
                    arrange(root);
                    QuietSession.Initialize(root);
                    try { EngineLifecycle.Start("Process", Path.Combine(root, "x.sqlite"), 30); throw new Exception("Accepted " + label); }
                    catch (InvalidOperationException error) when (error.Message == code) { }
                    catch (InvalidOperationException error) { throw new Exception($"{label}: {error.Message}"); }
                    Require(QuietSession.Engine is null, label + " registered an engine");
                }
                // A verified build still needs dotnet on PATH.
                string bare = FakeRoot(Path.Combine(directory, "fake-no-dotnet"));
                Build(bare, rid, ("QuietCli.Engine.dll", "a"), ("QuietCli.Engine.exe", "b"));
                QuietSession.Initialize(bare);
                string? path = Environment.GetEnvironmentVariable("PATH");
                try
                {
                    Environment.SetEnvironmentVariable("PATH", Path.Combine(directory, "absent"));
                    try { EngineLifecycle.Start("Process", Path.Combine(bare, "x.sqlite"), 30); throw new Exception("Started without dotnet"); }
                    catch (InvalidOperationException error) when (error.Message == "dotnet was not found on PATH.") { }
                }
                finally { Environment.SetEnvironmentVariable("PATH", path); }
                Require(QuietSession.Engine is null, "A start without dotnet registered an engine");
                await StopAsync(moduleRoot);
            });
        }
        finally
        {
            await StopAsync(moduleRoot);
            try { Directory.Delete(directory, true); } catch (IOException) { }
        }
    }

    /// <summary>Stops any engine and returns the session to the real module root.</summary>
    private static Task StopAsync(string moduleRoot)
    {
        try { EngineLifecycle.Stop(30); }
        finally { QuietSession.Initialize(moduleRoot); }
        return Task.CompletedTask;
    }

    /// <summary>A module root whose only inventoried resource is one native file of this platform.</summary>
    private static string FakeRoot(string root)
    {
        string native = $"resources/runtime/runtimes/{RuntimeInformation.RuntimeIdentifier}/native/n.bin";
        Write(root, native, "native");
        string digest = Convert.ToHexString(SHA256.HashData("native"u8.ToArray()));
        Write(root, "resources/dependencies.lock.json", JsonSerializer.Serialize(new { Files = new[] { new Dictionary<string, string> { ["Path"] = native, ["SHA256"] = digest } } }));
        return root;
    }

    /// <summary>Writes the runtime target list with one target.</summary>
    private static void Targets(string root, string rid) => Write(root, "runtime-targets.json", JsonSerializer.Serialize(new { Targets = new[] { new { Rid = rid } } }));

    /// <summary>Writes one engine binary of this platform.</summary>
    private static void Binary(string root, string name, string content = "a") => Write(root, $"lib/engine/{RuntimeInformation.RuntimeIdentifier}/{name}", content);

    /// <summary>Writes a build of this platform: its binaries, and a manifest naming them with their digests and another runtime.</summary>
    /// <param name="root">Module root.</param>
    /// <param name="manifestRid">Runtime the manifest claims.</param>
    /// <param name="binaries">Names and contents; a null content is listed but not written.</param>
    private static void Build(string root, string manifestRid, params (string Name, string? Content)[] binaries)
    {
        Targets(root, RuntimeInformation.RuntimeIdentifier);
        Binary(root, "QuietCli.Engine.dll");
        foreach (var (name, content) in binaries) if (content is not null) Binary(root, name, content);
        var listed = binaries.Select(binary => new { Path = binary.Name, SHA256 = Convert.ToHexString(SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(binary.Content ?? ""))) });
        Write(root, $"lib/engine/{RuntimeInformation.RuntimeIdentifier}/build-manifest.json", JsonSerializer.Serialize(new { RuntimeIdentifier = manifestRid, Binaries = listed }));
    }

    /// <summary>Writes one UTF-8 file, creating its directory.</summary>
    private static void Write(string root, string path, string text)
    {
        string full = Path.Combine(root, path);
        Directory.CreateDirectory(Path.GetDirectoryName(full)!);
        File.WriteAllText(full, text);
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }
}
