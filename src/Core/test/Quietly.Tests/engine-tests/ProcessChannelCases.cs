using System.Collections;
using System.ComponentModel;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Quietly;

/// <summary>Real native channels over short-lived children of this assembly: pipes everywhere, the console terminal on Windows.</summary>
internal static partial class ProcessChannelCases
{
    /// <summary>Bound of every wait, so a lost child fails the case instead of hanging it.</summary>
    private static readonly TimeSpan Bound = TimeSpan.FromSeconds(30);

    /// <summary>Registers the cases of this platform.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="moduleRoot">Core module root holding the Unix terminal bridge.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, string moduleRoot)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quiet-channel-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        string? dropped = Environment.GetEnvironmentVariable("QUIET_CHANNEL_DROP");
        Environment.SetEnvironmentVariable("QUIET_CHANNEL_DROP", "inherited");
        try
        {
            await run("a pipe channel passes arguments, directory and environment overrides, closes input and reports the exit code", async () =>
            {
                using var channel = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pipe", "echo", "a b", "q\"x", ""), CancellationToken.None);
                Require(channel.Id > 0 && channel is ITerminalChannel { SupportsResize: false }, "A pipe channel claimed a terminal");
                try { ((ITerminalChannel)channel).Resize(80, 24); throw new Exception("A pipe channel was resized"); }
                catch (InvalidOperationException refusal) when (refusal.Message == "Resize requires a terminal.") { }
                var output = new StreamReader(channel.Output).ReadToEndAsync();
                var error = new StreamReader(channel.Error).ReadToEndAsync();
                await channel.Input.WriteAsync("hello"u8.ToArray());
                channel.CloseInput();
                await channel.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                Require(channel.HasExited && channel.ExitCode == 7, "Exit code " + channel.ExitCode);
                Require(await error.WaitAsync(Bound) == "err", "The error stream changed");
                Expect(await output.WaitAsync(Bound), "hello", directory, ["a b", "q\"x", ""]);
            });

            await run("a pipe channel kills its child, ignores a second kill and refuses a cancelled or missing start", async () =>
            {
                using (var channel = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pipe", "hang"), CancellationToken.None))
                {
                    byte[] ready = new byte[1];
                    await channel.Output.ReadExactlyAsync(ready).AsTask().WaitAsync(Bound);
                    Require(!channel.HasExited && channel.ExitCode is null, "A running child reported an exit");
                    channel.Kill();
                    await channel.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                    Require(channel.HasExited, "A killed child kept running");
                    channel.Kill();
                }
                using var cancelled = new CancellationTokenSource();
                cancelled.Cancel();
                try { await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pipe", "echo"), cancelled.Token); throw new Exception("A cancelled start ran"); }
                catch (OperationCanceledException) { }
                var missing = Request(directory, "Pipe", "echo") with { FilePath = Path.Combine(directory, "missing-executable") };
                try { await new ProcessChannelFactory("").CreateAsync(missing, CancellationToken.None); throw new Exception("A missing executable started"); }
                catch (Win32Exception) { }
            });

            await run("a pipe channel kills its child's whole tree, releases the process on disposal and hides the console window", async () =>
            {
                string marker = Path.Combine(directory, "pipe-tree-" + Guid.NewGuid().ToString("N"));
                var channel = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pipe", "tree", marker), CancellationToken.None);
                await channel.Output.ReadExactlyAsync(new byte[1]).AsTask().WaitAsync(Bound);
                channel.Kill();
                await channel.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                // The grandchild writes its marker one second after it started, unless the kill took it too.
                await Task.Delay(TimeSpan.FromSeconds(2));
                Require(!File.Exists(marker), "The grandchild outlived the kill");
                channel.Dispose();
                try { _ = channel.Id; throw new Exception("A disposed pipe channel kept its process"); }
                catch (InvalidOperationException) { }
                if (OperatingSystem.IsWindows())
                {
                    using var hidden = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pipe", "console"), CancellationToken.None);
                    string seen = await new StreamReader(hidden.Output).ReadToEndAsync().WaitAsync(Bound);
                    Require(seen == "hidden", "The child got a console window: " + seen);
                }
            });

            if (OperatingSystem.IsWindows())
            {
                await run("a Windows terminal channel quotes arguments, merges its output, resizes and reports the exit code", async () =>
                {
                    string[] arguments = ["a b", "q\"x", "s\\\\", "", "t\\\"u", "plain", "tab\tx", "d\\e f", "g h\\", " lead"];
                    using var channel = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pty", "env", arguments), CancellationToken.None);
                    Require(channel is ConPtyChannel && channel.Id > 0 && channel.Error == Stream.Null && channel is ITerminalChannel { SupportsResize: true }, "Not a console terminal");
                    var output = ReadAllAsync(channel.Output);
                    ((ITerminalChannel)channel).Resize(999, 40);
                    await channel.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                    Require(channel.HasExited && channel.ExitCode == 7, "Exit code " + channel.ExitCode);
                    string text = Ansi().Replace(Encoding.UTF8.GetString(await output.WaitAsync(Bound)), "");
                    int start = text.IndexOf('{'), end = text.LastIndexOf('}');
                    Require(start >= 0 && end > start, "No report in the terminal output: " + text);
                    Expect(text[start..(end + 1)], "", directory, arguments);
                    Require(text.Contains("err", StringComparison.Ordinal), "The terminal did not merge the error stream");
                });

                await run("a Windows terminal channel sends an end-of-input key, kills its child and ignores a second kill", async () =>
                {
                    using var channel = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pty", "hang"), CancellationToken.None);
                    var output = ReadAllAsync(channel.Output);
                    channel.CloseInput();
                    Require(!channel.HasExited && channel.ExitCode is null, "A running child reported an exit");
                    channel.Kill();
                    await channel.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                    Require(channel.HasExited, "A killed child kept running");
                    channel.Kill();
                    await output.WaitAsync(Bound);
                });

                await run("a Windows terminal channel resizes its console, kills its child's whole tree and releases its streams and process on disposal", async () =>
                {
                    using (var sized = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pty", "size") with { Columns = 80 }, CancellationToken.None))
                    {
                        var output = ReadAllAsync(sized.Output);
                        ((ITerminalChannel)sized).Resize(120, 40);
                        await sized.Input.WriteAsync("go\r"u8.ToArray());
                        await sized.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                        string text = Ansi().Replace(Encoding.UTF8.GetString(await output.WaitAsync(Bound)), "");
                        Require(text.Contains("size=120x40;", StringComparison.Ordinal), "The console was not resized: " + text);
                    }
                    string marker = Path.Combine(directory, "terminal-tree-" + Guid.NewGuid().ToString("N"));
                    using (var tree = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pty", "announced", marker), CancellationToken.None))
                    {
                        var seen = new MemoryStream();
                        byte[] buffer = new byte[4096];
                        while (!Encoding.UTF8.GetString(seen.ToArray()).Contains("ready", StringComparison.Ordinal))
                        {
                            int count = await tree.Output.ReadAsync(buffer).AsTask().WaitAsync(Bound);
                            Require(count > 0, "The terminal ended before the child was ready");
                            seen.Write(buffer, 0, count);
                        }
                        var rest = ReadAllAsync(tree.Output);
                        tree.Kill();
                        await tree.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                        await Task.Delay(TimeSpan.FromSeconds(2));
                        Require(!File.Exists(marker), "The grandchild outlived the kill");
                        await rest.WaitAsync(Bound);
                    }
                    // Disposal releases every stream and the process; it does not end a child still attached, which its owner kills first.
                    var disposed = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pty", "hang"), CancellationToken.None);
                    using var attached = System.Diagnostics.Process.GetProcessById(disposed.Id);
                    var drained = ReadAllAsync(disposed.Output);
                    disposed.Dispose();
                    attached.Kill(true);
                    Require(attached.WaitForExit(10000), "The attached child did not end");
                    // A disposed stream reports itself closed only once the read still blocked on its handle returns, which the end of the console causes.
                    try { await drained.WaitAsync(Bound); } catch (ObjectDisposedException) { }
                    Require(!disposed.Input.CanWrite && !disposed.Output.CanRead, "Disposal kept a console stream open");
                    try { _ = disposed.Id; throw new Exception("A disposed terminal channel kept its process"); }
                    catch (InvalidOperationException) { }
                });

                await run("a Windows terminal channel writes its input and releases the console when a native step fails", async () =>
                {
                    using (var channel = await new ProcessChannelFactory("").CreateAsync(Request(directory, "Pty", "hang"), CancellationToken.None))
                    {
                        var output = ReadAllAsync(channel.Output);
                        await channel.Input.WriteAsync("x"u8.ToArray());
                        await channel.Input.FlushAsync();
                        channel.Kill();
                        await channel.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                        await output.WaitAsync(Bound);
                    }
                    // A missing executable fails CreateProcessW after the console exists; a zero size fails before it exists.
                    try { using var missing = new ConPtyChannel(Path.Combine(directory, "missing-" + Guid.NewGuid().ToString("N") + ".exe"), [], directory, new Hashtable(), 80, 24); throw new Exception("A missing executable started"); }
                    catch (Win32Exception) { }
                    try { using var empty = new ConPtyChannel(Environment.ProcessPath!, [], directory, new Hashtable(), 0, 0); throw new Exception("A zero-sized console was created"); }
                    catch (ArgumentException) { }
                });
            }
            else
            {
                await run("a console terminal channel is refused outside Windows", () =>
                {
                    try { using var channel = new ConPtyChannel("x", [], directory, new Hashtable(), 80, 24); throw new Exception("A console terminal started"); }
                    catch (PlatformNotSupportedException) { }
                    return Task.CompletedTask;
                });

                await run("a Unix terminal channel runs through the verified bridge, resizes, reports a refused size and exits", async () =>
                {
                    // Registered outside Windows only; the guard states it for the platform analyzer.
                    if (OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("UnixOnlyCase");
                    await using var bridge = new TerminalBridge();
                    var factory = new ProcessChannelFactory(await bridge.GetAsync(moduleRoot));
                    using var channel = await factory.CreateAsync(Request(directory, "Pty", "size") with { Columns = 80 }, CancellationToken.None);
                    Require(channel is PipeChannel and ITerminalChannel { SupportsResize: true }, "Not a bridge terminal");
                    var output = ReadAllAsync(channel.Output);
                    var terminal = (ITerminalChannel)channel;
                    terminal.Resize(120, 40);
                    // The bridge accepts at most 1000 columns and answers anything else with a refusal.
                    try { terminal.Resize(1001, 40); throw new Exception("The bridge accepted 1001 columns"); }
                    catch (IOException) { }
                    await channel.Input.WriteAsync("go\n"u8.ToArray());
                    await channel.Input.FlushAsync();
                    await channel.WaitAsync(CancellationToken.None).WaitAsync(Bound);
                    string text = Encoding.UTF8.GetString(await output.WaitAsync(Bound));
                    Require(text.Contains("size=120x40;", StringComparison.Ordinal), "The terminal was not resized: " + text);
                    Require(channel.ExitCode == 0, "Exit code " + channel.ExitCode);
                });
            }
        }
        finally
        {
            Environment.SetEnvironmentVariable("QUIET_CHANNEL_DROP", dropped);
            try { Directory.Delete(directory, true); } catch (IOException) { }
        }
    }

    /// <summary>A start request of the stub child in one stub mode.</summary>
    private static InvocationRequest Request(string directory, string transport, string mode, params string[] arguments) =>
        new("channel", EngineCaseHost.FileName, [.. EngineCaseHost.PrefixArguments, EngineDiagnosticsCases.StubArgument, mode, .. arguments], directory,
            new Hashtable { ["QUIET_CHANNEL_SET"] = "v", ["QUIET_CHANNEL_DROP"] = null }, transport, 1000, 24, 30, 30, 16384, [0], false, null);

    /// <summary>Checks the JSON report of an "echo" or "env" child.</summary>
    private static void Expect(string json, string input, string directory, string[] arguments)
    {
        using var report = JsonDocument.Parse(json);
        var root = report.RootElement;
        string Text(string name) => root.GetProperty(name).ValueKind == JsonValueKind.Null ? "<none>" : root.GetProperty(name).GetString()!;
        string actual = string.Join("|", Text("Input"), Text("Set"), Text("Drop"), Text("Tracking"), Text("Recall"));
        Require(actual == $"{input}|v|<none>|0|0", "Environment or input: " + actual);
        Require(Path.GetFullPath(Text("Directory")).TrimEnd(Path.DirectorySeparatorChar) == Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar), "Directory: " + Text("Directory"));
        string[] received = root.GetProperty("Arguments").EnumerateArray().Select(item => item.GetString()!).ToArray();
        Require(received.SequenceEqual(arguments), "Arguments: " + string.Join(" / ", received));
    }

    /// <summary>Reads a stream to its end in the background.</summary>
    private static async Task<byte[]> ReadAllAsync(Stream stream)
    {
        using var copy = new MemoryStream();
        try { await stream.CopyToAsync(copy); }
        catch (IOException) { }
        return copy.ToArray();
    }

    /// <summary>Terminal control sequences of the console host.</summary>
    [GeneratedRegex(@"\x1b(\[[0-9;?]*[ -/]*[@-~]|\][^\x07]*\x07|[@-Z\\-_])")]
    private static partial Regex Ansi();

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }
}
