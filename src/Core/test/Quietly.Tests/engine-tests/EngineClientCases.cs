using System.Collections;
using System.Collections.Specialized;
using System.IO.Pipes;
using System.Management.Automation;
using System.Text;
using System.Text.Json;
using Quietly;

/// <summary>The caller side of the engine: header encoding, in-process dispatch and framed exchanges with a stand-in engine.</summary>
internal static class EngineClientCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="moduleRoot">Core module root holding the native resources.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, string moduleRoot)
    {
        await run("engine headers encode every scalar kind, containers and objects as literal JSON, up to 32 levels", () =>
        {
            var custom = new PSObject();
            custom.Properties.Add(new PSNoteProperty("x", 1));
            var header = new OrderedDictionary
            {
                ["s"] = "t", ["b"] = true, ["i"] = 1, ["l"] = 5000000000L, ["h"] = (short)-2, ["y"] = (byte)3, ["u"] = ulong.MaxValue, ["ui"] = 4u,
                ["d"] = 1.5, ["f"] = 0.5f, ["m"] = 2.25m, ["n"] = null, ["a"] = new object?[] { 1, "x", null }, ["e"] = DayOfWeek.Monday, ["g"] = Guid.Empty,
                ["ts"] = TimeSpan.FromSeconds(1), ["dt"] = new DateTime(2026, 1, 2, 3, 4, 5), ["o"] = new Hashtable { ["k"] = 1 }, ["p"] = custom,
                ["w"] = new PSObject("wrapped"), ["c"] = new Point(), [new NullName()] = 0,
            };
            string json = Encoding.UTF8.GetString(HeaderJson.Encode(header));
            const string expected = """{"s":"t","b":true,"i":1,"l":5000000000,"h":-2,"y":3,"u":18446744073709551615,"ui":4,"d":1.5,"f":0.5,"m":2.25,"n":null,"a":[1,"x",null],"e":"Monday","g":"00000000-0000-0000-0000-000000000000","ts":"00:00:01","dt":"01/02/2026 03:04:05","o":{"k":1},"p":{"x":1},"w":"wrapped","c":{"X":1,"Y":2},"":0}""";
            Require(json == expected, "Encoded: " + json);
            foreach (string kind in new[] { "map", "array", "object" })
            {
                HeaderJson.Encode(Nest(33, kind));
                try { HeaderJson.Encode(Nest(34, kind)); throw new Exception("A header of " + kind + "s deeper than 32 levels was encoded"); }
                catch (InvalidOperationException error) when (error.Message == "HeaderTooDeep") { }
            }
            return Task.CompletedTask;
        });

        await run("engine headers decode to PowerShell objects with the narrowest integer, up to 48 levels", () =>
        {
            var decoded = (PSObject)HeaderJson.Decode("""{"a":[1,5000000000,1.5,"s",true,false,null],"o":{"k":{}}}""")!;
            var items = (object?[])decoded.Properties["a"].Value;
            Require(items[0] is int and 1 && items[1] is long and 5000000000 && items[2] is double and 1.5 && items[3] is "s" && items[4] is true && items[5] is false && items[6] is null, "Decoded scalars changed");
            Require(((PSObject)((PSObject)decoded.Properties["o"].Value).Properties["k"].Value).Properties.Count() == 0, "A nested object changed");
            Require(HeaderJson.Decode("null") is null && HeaderJson.Decode("\"x\"") is "x", "A root scalar changed");
            HeaderJson.Decode(new string('[', 48) + new string(']', 48));
            try { HeaderJson.Decode(new string('[', 49) + new string(']', 49)); throw new Exception("A 49-level header was decoded"); }
            catch (JsonException) { }
            Require(PropertyReader.Get(null, "x") is null && PropertyReader.Get(decoded, "missing") is null, "A missing property was invented");
            var adapted = MetadataAdapter.Instance(new Point());
            Require(adapted.Count == 2 && (int)adapted["X"]! == 1 && (int)adapted["Y"]! == 2, "Adaptation changed the properties");
            return Task.CompletedTask;
        });

        await run("the engine client dispatches in process, counts direct and JSON requests and reports a rejection with its code", async () =>
        {
            string directory = Path.Combine(Path.GetTempPath(), "quiet-client-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            var engine = new EngineConnection { Mode = "InProcess", Host = await InProcessEngine.CreateAsync(Path.Combine(directory, "client.sqlite"), moduleRoot) };
            try
            {
                var hello = EngineClient.Send(engine, new Hashtable { ["Action"] = "hello" }, [], 30);
                Require(PropertyReader.Get(PropertyReader.Get(hello.Header, "Data"), "ProtocolVersion") is 1, "Hello lost its data");
                EngineClient.Send(engine, new Hashtable { ["Action"] = "save", ["Kind"] = "invocation", ["Metadata"] = new Hashtable { ["InvocationId"] = "c1", ["Context"] = "client" } }, [], 30);
                var query = EngineClient.Send(engine, new Hashtable { ["Action"] = "query", ["From"] = 0L, ["To"] = long.MaxValue, ["Context"] = "client" }, [], 30);
                Require(((object?[])PropertyReader.Get(PropertyReader.Get(query.Header, "Data"), "Rows")!).Length == 1, "The JSON query lost its row");
                var start = new Hashtable
                {
                    ["Action"] = "start", ["InvocationId"] = "c2", ["FilePath"] = EngineCaseHost.FileName,
                    ["ArgumentList"] = EngineCaseHost.PrefixArguments.Append(EngineDiagnosticsCases.StubArgument).Append("echo").ToArray<object>(),
                    ["WorkingDirectory"] = directory, ["Environment"] = new Hashtable(), ["Transport"] = "Pipe", ["Columns"] = 80, ["Rows"] = 24,
                    ["TimeoutSeconds"] = 30.0, ["SuccessExitCodes"] = new object[] { 7 }, ["KeepInputOpen"] = true,
                };
                EngineClient.Send(engine, start, [], 30);
                EngineClient.Send(engine, new Hashtable { ["Action"] = "input", ["InvocationId"] = "c2" }, "client"u8.ToArray(), 30);
                EngineClient.Send(engine, new Hashtable { ["Action"] = "eof", ["InvocationId"] = "c2" }, [], 30);
                var stdout = new MemoryStream();
                for (int read = 0; read < 10000; read++)
                {
                    var next = EngineClient.Send(engine, new Hashtable { ["Action"] = "next", ["InvocationId"] = "c2" }, [], 30);
                    var data = PropertyReader.Get(next.Header, "Data");
                    if (PropertyReader.Get(data, "Stream") is "stdout") stdout.Write(next.Payload);
                    if (PropertyReader.Get(data, "Completed") is true) break;
                }
                Require(Encoding.UTF8.GetString(stdout.ToArray()).Contains("\"Input\":\"client\"", StringComparison.Ordinal), "The child lost its input");
                EngineClient.Send(engine, new Hashtable { ["Action"] = "resize", ["InvocationId"] = "c2", ["Columns"] = PSObject.AsPSObject(90), ["Rows"] = 30 }, [], 30);
            }
            catch (InvalidOperationException error) when (error.Message == "EngineRequestRejected: TerminalResizeUnavailable")
            {
                Require(error.Data["QuietCliRequestRejected"] is true && error.Data["Code"] is "InvalidOperationException", "The rejection lost its code");
                EngineClient.Send(engine, new Hashtable { ["Action"] = "release", ["InvocationId"] = "c2" }, [], 30);
                // Only the query travels as JSON; a rejected request still counts as exchanged.
                Require(engine.Requests >= 9 && engine.DirectRequests == engine.Requests - 1 && engine.MetadataJsonRequests == 1 && !engine.Broken, $"Counters {engine.Requests}/{engine.DirectRequests}/{engine.MetadataJsonRequests}");
                return;
            }
            finally
            {
                if (!engine.Broken) await engine.Host!.DisposeAsync();
                try { Directory.Delete(directory, true); } catch (IOException) { }
            }
            throw new Exception("A pipe child was resized");
        });

        await run("the engine client sends every in-process control and metadata action directly, without encoding its header", async () =>
        {
            string directory = Path.Combine(Path.GetTempPath(), "quiet-client-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            var engine = new EngineConnection { Mode = "InProcess", Host = await InProcessEngine.CreateAsync(Path.Combine(directory, "direct.sqlite"), moduleRoot) };
            try
            {
                Require(new EngineConnection().Mode == "" && new EngineConnection().Database == "", "A new connection has a mode or a database");
                object? Send(Hashtable header)
                {
                    try { return PropertyReader.Get(EngineClient.Send(engine, header, [], 30).Header, "Data"); }
                    catch (InvalidOperationException error) when (error.Message.StartsWith("EngineRequestRejected", StringComparison.Ordinal)) { return null; }
                }
                // A header too deep for JSON travels directly, since a direct request is never encoded.
                var cancel = new Hashtable { ["Action"] = "cancel", ["InvocationId"] = "missing", ["Pad"] = Nest(34) };
                Send(cancel);
                Require(cancel["RequestId"] is string { Length: 32 } id && id.All(Uri.IsHexDigit), "The request identity is not 32 hexadecimal digits: " + cancel["RequestId"]);
                Send(new Hashtable { ["Action"] = "exit", ["InvocationId"] = "missing", ["ExitCode"] = 1 });
                Send(new Hashtable { ["Action"] = "allocations", ["Precise"] = false });
                object? report = PropertyReader.Get(Send(new Hashtable { ["Action"] = "gain", ["From"] = 0L, ["To"] = long.MaxValue, ["Generic"] = false, ["GroupBy"] = "Context", ["MaxEvents"] = 5 }), "ReportId");
                string reportId = report as string ?? "missing";
                Send(new Hashtable { ["Action"] = "gain-poll", ["ReportId"] = reportId });
                Send(new Hashtable { ["Action"] = "gain-next", ["ReportId"] = reportId, ["After"] = 0 });
                Send(new Hashtable { ["Action"] = "gain-release", ["ReportId"] = reportId });
                Send(new Hashtable { ["Action"] = "scrub", ["Confirmed"] = false });
                Send(new Hashtable { ["Action"] = "shutdown" });
                Require(engine.Requests == 9 && engine.DirectRequests == 9 && engine.MetadataJsonRequests == 0 && engine.InputBytes == 0 && !engine.Broken,
                    $"Counters {engine.Requests}/{engine.DirectRequests}/{engine.MetadataJsonRequests}/{engine.InputBytes} broken={engine.Broken}");
            }
            finally
            {
                if (!engine.Broken) await engine.Host!.DisposeAsync();
                try { Directory.Delete(directory, true); } catch (IOException) { }
            }
        });

        await run("the engine client refuses an oversized block, a bad deadline and a broken connection, and breaks on a failed exchange", async () =>
        {
            string directory = Path.Combine(Path.GetTempPath(), "quiet-client-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var engine = new EngineConnection { Mode = "InProcess", Host = await InProcessEngine.CreateAsync(Path.Combine(directory, "broken.sqlite"), moduleRoot) };
                Refused("InputBlockTooLarge", () => EngineClient.Send(engine, new Hashtable { ["Action"] = "input", ["InvocationId"] = "x" }, new byte[16385], 30));
                foreach (double deadline in new[] { 0.04, 300.5, double.NaN })
                    Refused("InvalidIpcTimeout", () => EngineClient.Send(engine, new Hashtable { ["Action"] = "hello" }, [], deadline));
                EngineClient.Send(engine, new Hashtable { ["Action"] = "hello" }, [], 0.05);
                EngineClient.Send(engine, new Hashtable { ["Action"] = "hello" }, [], 300);
                try { EngineClient.Send(engine, new Hashtable { ["Action"] = "next", ["InvocationId"] = new string('x', 129) }, [], 30); throw new Exception("An oversized identity was sent"); }
                catch (IOException error) when (error.Message == "EngineCommunicationFailed: InvalidDataException") { }
                Require(engine.Broken, "A failed exchange left the connection usable");
                Refused("EngineDisconnected", () => EngineClient.Send(engine, new Hashtable { ["Action"] = "hello" }, [], 30));
            }
            finally { try { Directory.Delete(directory, true); } catch (IOException) { } }
        });

        await run("the engine client exchanges framed requests with an isolated engine, counts their bytes and refuses a stray reply", async () =>
        {
            using var standIn = new StandInEngine();
            var engine = new EngineConnection { Mode = "Process", Input = standIn.ToEngine, Output = standIn.FromEngine };
            var reply = EngineClient.Send(engine, new Hashtable { ["Action"] = "hello" }, "ping"u8.ToArray(), 30);
            Require(PropertyReader.Get(PropertyReader.Get(reply.Header, "Data"), "Echo") is "hello" && reply.Payload.SequenceEqual("ping"u8.ToArray()), "The framed reply changed");
            Require(engine.Requests == 1 && engine.MetadataJsonRequests == 1 && engine.DirectRequests == 0 && engine.InputBytes > 4 && engine.OutputBytes > 4, $"Counters {engine.InputBytes}/{engine.OutputBytes}");
            try { EngineClient.Send(engine, new Hashtable { ["Action"] = "reject" }, [], 30); throw new Exception("A rejection was accepted"); }
            catch (InvalidOperationException error) when (error.Message == "EngineRequestRejected: no" && error.Data["Code"] is "X") { }
            try { EngineClient.Send(engine, new Hashtable { ["Action"] = "stray" }, [], 30); throw new Exception("A stray reply was accepted"); }
            catch (IOException error) when (error.Message.StartsWith("EngineCommunicationFailed: InvalidDataException", StringComparison.Ordinal) && error.InnerException?.Message == "ProtocolMismatch") { }
            Require(engine.Broken && engine.Requests == 2, "A stray reply left the connection usable");
            await standIn.StopAsync();
        });
    }

    /// <summary>A header whose root dictionary holds a chain of nested containers of one kind, the innermost empty.</summary>
    /// <param name="levels">Levels in the chain, the root dictionary included.</param>
    /// <param name="kind">map, array or object.</param>
    private static Hashtable Nest(int levels, string kind = "map")
    {
        object? inner = null;
        for (int level = 1; level < levels; level++)
        {
            if (kind == "map") { var map = new Hashtable(); if (inner is not null) map["a"] = inner; inner = map; }
            else if (kind == "array") inner = inner is null ? Array.Empty<object>() : new[] { inner };
            else { var custom = new PSObject(); if (inner is not null) custom.Properties.Add(new PSNoteProperty("a", inner)); inner = custom; }
        }
        var root = new Hashtable();
        if (inner is not null) root["a"] = inner;
        return root;
    }

    /// <summary>Requires a client call to be refused before any exchange.</summary>
    private static void Refused(string message, Action action)
    {
        try { action(); }
        catch (InvalidOperationException error) when (error.Message == message) { return; }
        throw new Exception("Expected " + message);
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }

    /// <summary>A plain CLR object with two properties.</summary>
    private sealed class Point
    {
        /// <summary>First.</summary>
        public int X => 1;
        /// <summary>Second.</summary>
        public int Y => 2;
    }

    /// <summary>Dictionary key whose text is null.</summary>
    private sealed class NullName
    {
        /// <summary>Returns no text.</summary>
        public override string? ToString() => null;
    }

    /// <summary>Answers framed requests over anonymous pipes: "reject" is refused, "stray" gets another request identity, anything else is echoed.</summary>
    private sealed class StandInEngine : IDisposable
    {
        private readonly AnonymousPipeServerStream toEngineWriter = new(PipeDirection.Out), fromEngineWriter = new(PipeDirection.Out);
        private readonly AnonymousPipeClientStream toEngineReader, fromEngineReader;
        private readonly Task loop;

        /// <summary>Starts the answering loop.</summary>
        internal StandInEngine()
        {
            toEngineReader = new AnonymousPipeClientStream(PipeDirection.In, toEngineWriter.ClientSafePipeHandle);
            fromEngineReader = new AnonymousPipeClientStream(PipeDirection.In, fromEngineWriter.ClientSafePipeHandle);
            loop = Task.Run(AnswerAsync);
        }

        /// <summary>Stream the client writes requests to.</summary>
        internal Stream ToEngine => toEngineWriter;
        /// <summary>Stream the client reads replies from.</summary>
        internal Stream FromEngine => fromEngineReader;

        /// <summary>Reads each request and writes its answer until the client side closes.</summary>
        private async Task AnswerAsync()
        {
            var protocol = new Protocol(toEngineReader, fromEngineWriter);
            while (await protocol.ReadAsync(CancellationToken.None) is { } packet)
            {
                string action = packet.Header.GetProperty("Action").GetString()!, id = packet.Header.GetProperty("RequestId").GetString()!;
                object answer = action switch
                {
                    "reject" => new { Version = 1, RequestId = id, Ok = false, Error = new { Code = "X", Message = "no" } },
                    "stray" => new { Version = 1, RequestId = "other", Ok = true },
                    _ => (object)new { Version = 1, RequestId = id, Ok = true, Data = new { Echo = action } },
                };
                await protocol.WriteAsync(answer, packet.Payload, CancellationToken.None);
            }
        }

        /// <summary>Closes the request stream and waits for the loop to end.</summary>
        internal async Task StopAsync()
        {
            toEngineWriter.Dispose();
            await loop.WaitAsync(TimeSpan.FromSeconds(10));
        }

        /// <inheritdoc />
        public void Dispose()
        {
            toEngineWriter.Dispose(); fromEngineWriter.Dispose(); toEngineReader.Dispose(); fromEngineReader.Dispose();
        }
    }
}
