using System.Reflection;
using System.Text;
using System.Text.Json;
using Quietly;

/// <summary>The isolated engine's protocol loop, served over memory streams instead of the standard streams.</summary>
internal static class EngineServerCases
{
    /// <summary>Upper bound of one served conversation.</summary>
    private static readonly TimeSpan Bound = TimeSpan.FromSeconds(30);

    /// <summary>Registers the cases; each one owns its database.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="moduleRoot">Core module root holding the native resources.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, string moduleRoot)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quiet-server-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        Type program = typeof(EngineSession).Assembly.GetType("Program", throwOnError: true)!;
        MethodInfo serve = program.GetMethod("RunAsync", BindingFlags.Static | BindingFlags.NonPublic)!;
        Task<int> Serve(string[] arguments, Stream input, Stream output, TextWriter diagnostics) =>
            ((Task<int>)serve.Invoke(null, [arguments, input, output, diagnostics])!).WaitAsync(Bound);
        string[] Arguments(string name) => ["--database", Path.Combine(directory, name), "--module-root", moduleRoot];
        try
        {
            await run("the engine server refuses malformed arguments before opening a session", async () =>
            {
                object? entry = typeof(EngineSession).Assembly.EntryPoint!.Invoke(null, [Array.Empty<string>()]);
                Require((entry is Task<int> pending ? await pending.WaitAsync(Bound) : (int)entry!) == 2, "The entry point accepted no arguments");
                foreach (string[] arguments in new[]
                {
                    new[] { "--database", "a" },
                    ["--db", "a", "--module-root", moduleRoot],
                    ["--database", "a", "--root", moduleRoot],
                    ["--database", "a", "--module-root", "relative"],
                })
                    Require(await Serve(arguments, Stream.Null, Stream.Null, TextWriter.Null) == 2, "Accepted: " + string.Join(" ", arguments));
            });

            await run("the engine server answers each request, reports a failed one and stops at shutdown or end of input", async () =>
            {
                var output = new MemoryStream();
                int code = await Serve(Arguments("served.sqlite"), await Frames(new { Action = "no-such-action" }, new { Action = "hello" }, new { Action = "shutdown" }, new { Action = "never-read" }), output, TextWriter.Null);
                List<JsonElement> replies = await Replies(output);
                Require(code == 0 && replies.Count == 3, "Served: " + code + " " + replies.Count);
                Require(!replies[0].GetProperty("Ok").GetBoolean() && replies[0].GetProperty("Error").GetProperty("Code").GetString()!.Length > 0, "A failed request was not reported: " + replies[0]);
                Require(replies[1].GetProperty("Ok").GetBoolean() && replies[1].GetProperty("RequestId").GetString() == "r2", "A served request did not continue the loop: " + replies[1]);
                Require(replies[2].GetProperty("Ok").GetBoolean() && replies[2].GetProperty("RequestId").GetString() == "r3", "Shutdown was not acknowledged: " + replies[2]);
                Require(await Serve(Arguments("eof.sqlite"), new MemoryStream(), Stream.Null, TextWriter.Null) == 0, "End of input did not end the server cleanly");
            });

            await run("the engine server stops with code 3 on a malformed frame or a reply it cannot write", async () =>
            {
                var diagnostics = new StringWriter();
                var malformed = new MemoryStream();
                byte[] header = JsonSerializer.SerializeToUtf8Bytes(new { Version = 2, RequestId = "v", Action = "shutdown" });
                await FrameCodec.WriteAsync(malformed, header, Array.Empty<byte>(), CancellationToken.None);
                malformed.Position = 0;
                Require(await Serve(Arguments("malformed.sqlite"), malformed, Stream.Null, diagnostics) == 3
                    && diagnostics.ToString().Contains("QuietCli2 protocol stopped: InvalidDataException", StringComparison.Ordinal), "A malformed frame: " + diagnostics);
                foreach (Exception failure in new Exception[] { new OperationCanceledException("SyntheticCancellation"), new TimeoutException("SyntheticTimeout"), new IOException("SyntheticWriteFailure") })
                {
                    diagnostics.GetStringBuilder().Clear();
                    Require(await Serve(Arguments("unwritable.sqlite"), await Frames(new { Action = "shutdown" }), new FailingStream(failure), diagnostics) == 3
                        && diagnostics.ToString().Contains("QuietCli2 protocol stopped: " + failure.GetType().Name, StringComparison.Ordinal), "An unwritable reply: " + diagnostics);
                }
            });

            await run("the engine server stops with code 3 when the session cancels a request, without answering it", async () =>
            {
                // A deadline too short to measure cancels the start before any process exists.
                var start = new
                {
                    Action = "start", InvocationId = "c1", FilePath = EngineCaseHost.FileName, ArgumentList = new[] { "unused" }, WorkingDirectory = Path.GetTempPath(),
                    Environment = new Dictionary<string, string?>(), Transport = "Pipe", Columns = 80, Rows = 24, TimeoutSeconds = 1e-9, SuccessExitCodes = new[] { 0 }, KeepInputOpen = false,
                };
                var diagnostics = new StringWriter();
                var output = new MemoryStream();
                int code = await Serve(Arguments("cancelled.sqlite"), await Frames(start, new { Action = "hello" }), output, diagnostics);
                Require(code == 3 && (await Replies(output)).Count == 0 && diagnostics.ToString().Contains("QuietCli2 protocol stopped: OperationCanceledException", StringComparison.Ordinal),
                    "A cancelled request: " + code + " " + diagnostics);
            });
        }
        finally
        {
            try { Directory.Delete(directory, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>Encodes requests as consecutive frames numbered r1, r2 and so on.</summary>
    private static async Task<MemoryStream> Frames(params object[] requests)
    {
        var stream = new MemoryStream();
        int number = 0;
        foreach (object request in requests)
        {
            var header = JsonSerializer.SerializeToElement(request).EnumerateObject().ToDictionary(property => property.Name, property => (object)property.Value);
            header["Version"] = 1; header["RequestId"] = "r" + ++number;
            await FrameCodec.WriteAsync(stream, JsonSerializer.SerializeToUtf8Bytes(header), Array.Empty<byte>(), CancellationToken.None);
        }
        stream.Position = 0;
        return stream;
    }

    /// <summary>Decodes every reply frame the server wrote.</summary>
    private static async Task<List<JsonElement>> Replies(MemoryStream output)
    {
        var replies = new List<JsonElement>();
        var input = new MemoryStream(output.ToArray());
        byte[] lengths = new byte[8];
        while (await input.ReadAsync(lengths.AsMemory(0, 8)) == 8)
        {
            (int headerSize, int payloadSize) = FrameCodec.ParseLengths(lengths);
            (byte[] header, _) = await FrameCodec.ReadBodyAsync(input, headerSize, payloadSize, CancellationToken.None);
            replies.Add(JsonDocument.Parse(Encoding.UTF8.GetString(header)).RootElement.Clone());
        }
        return replies;
    }

    /// <summary>A reply stream whose every write fails with the given exception.</summary>
    private sealed class FailingStream(Exception failure) : MemoryStream
    {
        /// <inheritdoc />
        public override void Write(byte[] buffer, int offset, int count) => throw failure;
        /// <inheritdoc />
        public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) => Task.FromException(failure);
        /// <inheritdoc />
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) => ValueTask.FromException(failure);
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
