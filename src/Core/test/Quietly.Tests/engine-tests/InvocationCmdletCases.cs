using System.Collections;
using System.Diagnostics;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Contract, property and fuzz cases for the compiled invocation lifecycle, driven through a real PowerShell runspace.</summary>
internal static class InvocationCmdletCases
{
    /// <summary>Fixed seed retained so any failing generated value can be replayed deterministically.</summary>
    private const int Seed = 20261112;

    /// <summary>Runs every invocation case; telemetry must already be disabled for the shared configuration snapshot.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace exposing the invocation and handler cmdlets.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        shared = runspace;
        string binary = Path.GetFileNameWithoutExtension(Environment.ProcessPath)!;
        string path = Environment.ProcessPath!;

        await run("invocation of a registered handler returns an immutable finalized local result", () =>
        {
            Register(runspace, "probe-ok", binary, "42");
            try
            {
                var result = Call(runspace, path, "@{}");
                Require(Text(result, "Outcome") == "Success" && Member(result, "Data") is 42, "Handler outcome or data lost");
                Require(Member(result, "ParentId") is null && Text(result, "RootId") == Text(result, "InvocationId"), "Root identity wrong");
                Require(Text(Member(result, "Execution")!, "State") == "Finalized", "Execution snapshot not finalized: " + Dump(result));
                Require((bool)Member(Member(result, "Completeness")!, "Source")! && (bool)Member(Member(result, "Completeness")!, "Analysis")!, "Completeness lost");
                Require(PSObject.AsPSObject(result).TypeNames[0] == "Quietly.Result", "Result type name lost");
                foreach (string name in new[] { "Execution", "Completeness" })
                    ExpectFailure(() => DeliveryCmdletCases.Script(runspace, "param($r) $r." + name + " = 1", result), "Final property " + name + " is writable");
                Require(QuietCallState.Depth == 0, "Call stack leaked");
                Require(Member(Member(result, "Measurement"), "Phases") is null, "Ordinary invocation enabled diagnostic timers");
                var measured = Call(runspace, path, "@{MeasurePhases=$true}");
                var phases = Member(Member(measured, "Measurement"), "Phases");
                Require(phases is not null && Convert.ToDouble(Member(phases, "ResultConstructionMs")) >= 0, "Explicit result construction timer missing");
                Require(Member(phases, "SaveRoundTripMs") is null && Member(phases, "Storage") is null, "Disabled telemetry measured a fictitious save");
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-ok"); }
            return Task.CompletedTask;
        });

        await run("invocation without a handler is unsupported and a missing executable fails with stable diagnostics", () =>
        {
            var unsupported = Call(runspace, path, "@{}");
            Require(Text(unsupported, "Outcome") == "Unsupported" && Text(((IEnumerable)Member(unsupported, "Error")!).Cast<object>().Single(), "Code") == "HandlerNotFound", "Unsupported call mis-reported: " + Dump(unsupported));
            var missing = Call(runspace, Path.Combine(Path.GetTempPath(), "quiet-missing-" + Guid.NewGuid().ToString("N")), "@{}");
            Require(Text(missing, "Outcome") == "Failed" && Text(((IEnumerable)Member(missing, "Error")!).Cast<object>().First(), "Code") == "InvocationFailed", "Missing executable mis-reported");
            Require(!(bool)Member(Member(missing, "Completeness")!, "Analysis")!, "Failed call claimed a complete analysis");
            Require(QuietCallState.Depth == 0, "Call stack leaked after failures");
            return Task.CompletedTask;
        });

        await run("nested invocations inherit identity, context and aggregate children", () =>
        {
            Register(runspace, "probe-inner", binary, "'inner'");
            Register(runspace, "probe-nested", binary, "Invoke-QuietCall @{FilePath=$rt.Request['FilePath'];Environment=@{};AsObject=$true;HandlerId='probe-inner'}");
            try
            {
                var outer = Call(runspace, path, "@{Context='ctx';HandlerId='probe-nested'}");
                var inner = Member(outer, "Data");
                Require(Text(outer, "Outcome") == "Success" && inner is not null, "Outer outcome wrong: " + Dump(outer));
                Require(Text(inner, "ParentId") == Text(outer, "InvocationId") && Text(inner, "RootId") == Text(outer, "RootId") && Text(inner, "Context") == "ctx", $"Nested identity not inherited: parent={Text(inner, "ParentId")}/{Text(outer, "InvocationId")} root={Text(inner, "RootId")}/{Text(outer, "RootId")} ctx={Text(inner, "Context")}");
                Require(Text(inner, "Outcome") == "Success" && Member(inner, "Data") as string == "inner", "Child outcome lost: " + Dump(inner!));
                Require(Convert.ToInt32(Member(Member(outer, "Execution"), "Children")) == 1, "Child not aggregated");
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-nested; Unregister-QuietHandler probe-inner"); }
            return Task.CompletedTask;
        });

        await run("data and state factories run once per call and must return exactly one value", () =>
        {
            Register(runspace, "probe-factory", binary, "$rt.Data");
            try
            {
                var random = new Random(Seed);
                var seen = new HashSet<object>(ReferenceEqualityComparer.Instance);
                for (int round = 0; round < 25; round++)
                {
                    int size = random.Next(0, 4);
                    var result = Call(runspace, path, $"@{{DataFactory={{,(@(1..{size}) | % {{ $_ }})}}}}");
                    var data = Member(result, "Data");
                    Require(data is not null && seen.Add(data), "Factory value was shared between calls");
                }
                foreach (string bad in new[] { "@{DataFactory={}}", "@{DataFactory={1;2}}", "@{StateFactory={1}}", "@{StateFactory={@{};@{}}}" })
                    ExpectFailure(() => Call(runspace, path, bad), "Invalid factory accepted: " + bad);
                Require(QuietCallState.Depth == 0, "Call stack leaked after factory failures");
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-factory"); }
            return Task.CompletedTask;
        });

        await run("invocation rejects an input path redirected through a linked ancestor", () =>
        {
            string link = Path.Combine(Path.GetTempPath(), "quiet-input-link-" + Guid.NewGuid().ToString("N"));
            string real = Path.Combine(Path.GetTempPath(), "quiet-input-real-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(real);
            File.WriteAllText(Path.Combine(real, "input.txt"), "x");
            try
            {
                if (!TryLink(link, real)) return Task.CompletedTask; // platform or privileges forbid linking; nothing to verify here
                string throughLink = Path.Combine(link, "input.txt");
                // The guard runs before the native process starts; -OnOutput/-OnComplete are never invoked.
                // Supply the facade's complete native request, including working directory and terminal defaults.
                var result = DeliveryCmdletCases.Script(runspace,
                    "param($path,$inputPath) $o = Read-QuietArguments -Arguments @('-AsObject','-InputPath',$inputPath,'-OnOutput',{},'-OnComplete',{},$path); Invoke-QuietCall $o",
                    path, throughLink).Single();
                string message = Text(((IEnumerable)Member(result, "Error")!).Cast<object>().First(), "Message");
                Require(Text(result, "Outcome") == "Failed" && message.Contains("QuietInputPathLinkRejected"), "Linked InputPath was not rejected: " + Dump(result));
            }
            finally
            {
                try { Directory.Delete(link, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                try { Directory.Delete(real, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            }
            return Task.CompletedTask;
        });

        await run("property: Emit preserves Type and arbitrary Data references without inspecting payloads", () =>
        {
            var random = new Random(Seed);
            string[] kinds = ["Progress", "été漢字🙂", "", "line\nwith\ttabs", "'{}[]:,$"];
            var custom = new PSObject();
            custom.Properties.Add(new PSNoteProperty("Type", "payload-type"));
            custom.Properties.Add(new PSScriptProperty("Forbidden", ScriptBlock.Create("throw 'EventPayloadInspected'")));
            object?[] payloads = [null, 0, false, "", "été漢字🙂", new object?[] { 1, null, "two" }, new Hashtable { ["Type"] = "payload-type", ["Data"] = 42 }, custom];
            Register(runspace, "probe-emit-payload", binary, "$rt.Emit($global:quietEventKind,$global:quietEventPayload); 'ok'");
            foreach (string kind in kinds)
            {
                foreach (object? payload in payloads.OrderBy(_ => random.Next()))
                {
                    runspace.SessionStateProxy.SetVariable("quietEventKind", kind);
                    runspace.SessionStateProxy.SetVariable("quietEventPayload", payload);
                    var result = Call(runspace, path, "@{HandlerId='probe-emit-payload';CollectEvents=$true;Listeners={param($e,$rt) $global:quietEventObserved=$e}}");
                    Require(Text(result, "Outcome") == "Success", "Event emission failed: " + Dump(result));
                    var observed = PSObject.AsPSObject(((IEnumerable)Member(result, "Events")!).Cast<object>().Single());
                    Require(ReferenceEquals(observed, runspace.SessionStateProxy.GetVariable("quietEventObserved")), "Listener and collection received different envelopes");
                    Require(observed.TypeNames[0] == "Quietly.Event", "Event type name lost");
                    Require(observed.Properties.Select(p => p.Name).SequenceEqual(["Type", "Data"]), "Event envelope fields changed");
                    Require(Text(observed, "Type") == kind, "Event Type changed");
                    object? actual = Member(observed, "Data");
                    Require(payload is null ? actual is null : payload.GetType().IsValueType ? Equals(payload, actual) : ReferenceEquals(payload, actual), "Event payload was replaced, enumerated or serialized");
                }
            }
            var untouched = DeliveryCmdletCases.Script(runspace, "$p=[pscustomobject]@{Type='custom';Data='nested'}; $p.PSObject.Properties.Add([System.Management.Automation.PSScriptProperty]::new('Forbidden',{throw 'EventPayloadInspected'})); $r=[Quietly.Cmdlets.QuietRuntime]::new(); $r.Emit('Custom',$p); if($r.Events.Count){throw 'EventRetainedWithoutCollection'}; 'ok'").Single();
            Require(Convert.ToString(untouched) == "ok", "Transient event inspected its payload");
            DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-emit-payload; $global:quietEventKind=$null; $global:quietEventPayload=$null; $global:quietEventObserved=$null");
            return Task.CompletedTask;
        });

        await run("Emit distributes to every listener in registration order and CollectEvents explicitly records emitted values independently from listeners", () =>
        {
            Register(runspace, "probe-emit-order", binary, "$rt.Emit('Item','a'); $rt.Emit('Item','b'); $rt.Emit('Item','c'); 'ok'");
            var order = new List<string>();
            runspace.SessionStateProxy.SetVariable("quietEmitOrder", order);
            try
            {
                var result = Call(runspace, path, "@{HandlerId='probe-emit-order';CollectEvents=$true;Listeners=@({param($e,$rt) $global:quietEmitOrder.Add('L1:'+$e.Data)},{param($e,$rt) $global:quietEmitOrder.Add('L2:'+$e.Data)})}");
                Require(Text(result, "Outcome") == "Success", "Emit with listeners changed Outcome: " + Dump(result));
                string[] events = ((IEnumerable)Member(result, "Events")!).Cast<object>().Select(e => Text(e, "Data")).ToArray();
                Require(events.SequenceEqual(["a", "b", "c"]), "Events did not record every emitted value in order: " + string.Join(",", events));
                Require(order.SequenceEqual(["L1:a", "L2:a", "L1:b", "L2:b", "L1:c", "L2:c"]), "Listener distribution order wrong: " + string.Join(",", order));
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-emit-order; $global:quietEmitOrder=$null"); }
            return Task.CompletedTask;
        });

        await run("property: Emit retains nothing and omits Events unless this call explicitly enables collection", () =>
        {
            var random = new Random(Seed);
            for (int round = 0; round < 32; round++)
            {
                int count = random.Next(0, 20);
                Register(runspace, "probe-emit-opt-in", binary, $"for($i=0;$i -lt {count};$i++){{$rt.Emit('Item',$i)}}; $rt.Events.Count");
                try
                {
                    foreach (bool collect in new[] { false, true })
                    {
                        var result = Call(runspace, path, "@{HandlerId='probe-emit-opt-in';CollectEvents=$" + collect.ToString().ToLowerInvariant() + "}");
                        Require(Convert.ToInt32(Member(result, "Data")) == (collect ? count : 0), "Unrequested event history retained");
                        Require((PSObject.AsPSObject(result).Properties["Events"] is not null) == collect, "Events field presence is not opt-in");
                    }
                    var ordinary = Call(runspace, path, "@{HandlerId='probe-emit-opt-in'}");
                    Require(Convert.ToInt32(Member(ordinary, "Data")) == 0 && PSObject.AsPSObject(ordinary).Properties["Events"] is null, "Omitted switch enabled collection");
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-emit-opt-in"); }
            }
            return Task.CompletedTask;
        });

        await run("a throwing listener is disabled after its first failure, without affecting other listeners, the Outcome or AnalysisComplete", () =>
        {
            Register(runspace, "probe-emit-fail", binary, "$rt.Emit('Item','a'); $rt.Emit('Item','b'); $rt.Emit('Item','c'); 'ok'");
            var survivorCalls = new List<string>();
            runspace.SessionStateProxy.SetVariable("quietEmitSurvivor", survivorCalls);
            try
            {
                var result = Call(runspace, path, "@{HandlerId='probe-emit-fail';Listeners=@({param($e,$rt) throw 'boom'},{param($e,$rt) $global:quietEmitSurvivor.Add($e.Data)})}");
                Require(Text(result, "Outcome") == "Success", "A listener failure changed Outcome: " + Dump(result));
                Require((bool)Member(Member(result, "Completeness")!, "Analysis")!, "A listener failure marked the analysis incomplete: " + Dump(result));
                Require(survivorCalls.Count == 3, "Surviving listener was not called for every emitted event: " + survivorCalls.Count);
                var errors = ((IEnumerable)Member(result, "Error")!).Cast<object>().ToArray();
                Require(errors.Length == 1 && Text(errors[0], "Code") == "ListenerFailed", "Failing listener was retried after its first failure, or its failure was lost: " + Dump(result));
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-emit-fail; $global:quietEmitSurvivor=$null"); }
            return Task.CompletedTask;
        });

        await run("-Listeners accepts a lone ScriptBlock or a sequence of ScriptBlocks and rejects every other generated shape", () =>
        {
            Register(runspace, "probe-emit-shape", binary, "$rt.Emit('Item','x'); 'ok'");
            try
            {
                var lone = Call(runspace, path, "@{HandlerId='probe-emit-shape';Listeners={param($e,$rt) $null}}");
                Require(Text(lone, "Outcome") == "Success", "A lone ScriptBlock listener was rejected: " + Dump(lone));
                var array = Call(runspace, path, "@{HandlerId='probe-emit-shape';Listeners=@({param($e,$rt) $null},{param($e,$rt) $null})}");
                Require(Text(array, "Outcome") == "Success", "An array of ScriptBlock listeners was rejected: " + Dump(array));
                var random = new Random(Seed);
                for (int round = 0; round < 20; round++)
                {
                    var items = new List<string>();
                    for (int i = 0; i < random.Next(0, 3); i++) items.Add("{param($e,$rt) $null}");
                    for (int i = 0; i < random.Next(1, 3); i++)
                        items.Add(random.Next(0, 3) switch { 0 => random.Next(-1000, 1000).ToString(), 1 => "'invalid-" + round + "-" + i + "'", _ => "@{}" });
                    for (int i = items.Count - 1; i > 0; i--) { int j = random.Next(0, i + 1); (items[i], items[j]) = (items[j], items[i]); }
                    string listeners = "Listeners=@(" + string.Join(",", items) + ")";
                    ExpectFailure(() => Call(runspace, path, "@{HandlerId='probe-emit-shape';" + listeners + "}"), "Invalid -Listeners shape accepted at round " + round + ": " + listeners);
                }
                Require(QuietCallState.Depth == 0, "Call stack leaked after -Listeners rejections");
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-emit-shape"); }
            return Task.CompletedTask;
        });

        await run("a nested invocation does not inherit the parent's -Listeners unless explicitly re-passed", () =>
        {
            Register(runspace, "probe-emit-inner", binary, "$rt.Emit('Item','inner'); 'okInner'");
            Register(runspace, "probe-emit-outer", binary, "$rt.Emit('Item','outer'); Invoke-QuietCall @{FilePath=$rt.Request['FilePath'];Environment=@{};AsObject=$true;HandlerId='probe-emit-inner'}");
            var outerHits = new List<string>();
            runspace.SessionStateProxy.SetVariable("quietEmitOuterHits", outerHits);
            try
            {
                var outer = Call(runspace, path, "@{HandlerId='probe-emit-outer';Listeners={param($e,$rt) $global:quietEmitOuterHits.Add($e.Data)}}");
                var inner = Member(outer, "Data");
                Require(Text(outer, "Outcome") == "Success" && inner is not null, "Outer invocation with a nested call failed: " + Dump(outer));
                Require(PSObject.AsPSObject(outer).Properties["Events"] is null && PSObject.AsPSObject(inner!).Properties["Events"] is null, "Nested calls collected events without opting in");
                Require(outerHits.SequenceEqual(["outer"]), "The nested call's Emit reached the parent's listener although -Listeners was not re-passed: " + string.Join(",", outerHits));
                Register(runspace, "probe-emit-outer-forwarded", binary, "$rt.Emit('Item','outer'); Invoke-QuietCall @{FilePath=$rt.Request['FilePath'];Environment=@{};AsObject=$true;HandlerId='probe-emit-inner';Listeners=$rt.Listeners}");
                outerHits.Clear();
                var forwarded = Call(runspace, path, "@{HandlerId='probe-emit-outer-forwarded';Listeners={param($e,$rt) $global:quietEmitOuterHits.Add($e.Data)}}");
                Require(Text(forwarded, "Outcome") == "Success" && outerHits.SequenceEqual(["outer", "inner"]), "Explicitly forwarded listeners were not attached to the nested call");
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-emit-outer; Unregister-QuietHandler probe-emit-outer-forwarded; Unregister-QuietHandler probe-emit-inner; $global:quietEmitOuterHits=$null"); }
            return Task.CompletedTask;
        });

        await run("property: every listener is called exactly once per emitted event, for generated emit and listener counts, with an independently generated expectation", () =>
        {
            var random = new Random(Seed);
            for (int round = 0; round < 25; round++)
            {
                int emitCount = random.Next(1, 7);
                int listenerCount = random.Next(1, 4);
                string id = "probe-emit-property-" + round;
                string execute = string.Join("; ", Enumerable.Range(0, emitCount).Select(i => $"$rt.Emit('Item',{i})")) + "; 'ok'";
                Register(runspace, id, binary, execute);
                var counts = new int[listenerCount];
                runspace.SessionStateProxy.SetVariable("quietEmitCounts", counts);
                try
                {
                    string listeners = string.Join(",", Enumerable.Range(0, listenerCount).Select(j => $"{{param($e,$rt) $global:quietEmitCounts[{j}]++}}"));
                    var result = Call(runspace, path, $"@{{HandlerId='{id}';CollectEvents=$true;Listeners=@({listeners})}}");
                    Require(Text(result, "Outcome") == "Success", $"Round {round}: Outcome changed: " + Dump(result));
                    int observedEvents = ((IEnumerable)Member(result, "Events")!).Cast<object?>().Count();
                    Require(observedEvents == emitCount, $"Round {round}: Events count {observedEvents} != generated {emitCount}");
                    for (int j = 0; j < listenerCount; j++)
                        Require(counts[j] == emitCount, $"Round {round}: listener {j} was called {counts[j]} times, expected {emitCount}");
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler " + id + "; $global:quietEmitCounts=$null"); }
            }
            return Task.CompletedTask;
        });

        await run("property: generated observer failures disable only that observer at its first failing event", () =>
        {
            var random = new Random(Seed);
            for (int round = 0; round < 40; round++)
            {
                int emitCount = random.Next(1, 8), listenerCount = random.Next(1, 5);
                int[] failureAt = Enumerable.Range(0, listenerCount).Select(_ => random.Next(0, emitCount + 1)).ToArray();
                int[] calls = new int[listenerCount];
                runspace.SessionStateProxy.SetVariable("quietFailureCounts", calls);
                string id = "probe-emit-failure-property";
                Register(runspace, id, binary, string.Join(";", Enumerable.Range(0, emitCount).Select(i => $"$rt.Emit('Item',{i})")) + ";'ok'");
                try
                {
                    string listeners = string.Join(",", Enumerable.Range(0, listenerCount).Select(i => $"{{param($e,$rt) $global:quietFailureCounts[{i}]++; if($e.Data -eq {failureAt[i]}){{throw 'generated'}}}}"));
                    var result = Call(runspace, path, $"@{{HandlerId='{id}';CollectEvents=$true;Listeners=@({listeners})}}");
                    Require(Text(result, "Outcome") == "Success" && (bool)Member(Member(result, "Completeness"), "Analysis")!, $"Round {round}: an observer changed analysis");
                    for (int i = 0; i < listenerCount; i++) Require(calls[i] == Math.Min(emitCount, failureAt[i] + 1), $"Seed {Seed}, round {round}, listener {i}: failure boundary changed");
                    Require(((IEnumerable)Member(result, "Error")!).Cast<object>().Count() == failureAt.Count(at => at < emitCount), $"Round {round}: observer errors were duplicated/lost");
                }
                finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler " + id + "; $global:quietFailureCounts=$null"); }
            }
            return Task.CompletedTask;
        });

        await run("splat value options keep their arrays, dictionaries and callbacks without switch coercion", () =>
        {
            var random = new Random(Seed);
            for (int round = 0; round < 30; round++)
            {
                runspace.SessionStateProxy.SetVariable("quietSplatPath", path);
                runspace.SessionStateProxy.SetVariable("quietSplatCount", random.Next(0, 6));
                var observed = DeliveryCmdletCases.Script(runspace, "function Test-SplatArguments { $r=Read-QuietArguments $args; if($r.Listeners.Count -ne 2 -or $r.Listeners[0] -isnot [scriptblock] -or $r.Data.Value -ne 42 -or $r.ArgumentList.Count -ne $global:quietSplatCount -or $r.FilePath -cne $global:quietSplatPath -or $r.OnComplete -isnot [scriptblock] -or !$r.AsObject){throw 'SplatValuesCoerced'} }; $o=@{Listeners=@({param($e,$r)},{param($e,$r)});Data=@{Value=42};OnComplete={param($r)$r.Data};ArgumentList=@(for($i=0;$i -lt $global:quietSplatCount;$i++){'item-'+$i});FilePath=$global:quietSplatPath;AsObject=$true}; Test-SplatArguments @o");
                Require(observed.Count == 0, $"Round {round}: argument parsing emitted incidental output");
            }
            return Task.CompletedTask;
        });

        await run("event delivery applies item budgets without altering the local event sequence", () =>
        {
            Register(runspace, "probe-emit-delivery", binary, "$rt.Emit('Item','a'); $rt.Emit('Item','b'); $rt.Emit('Item','c'); 'ok'");
            try
            {
                var result = Call(runspace, path, "@{HandlerId='probe-emit-delivery';CollectEvents=$true}");
                runspace.SessionStateProxy.SetVariable("quietEventDelivery", result);
                string json = Convert.ToString(DeliveryCmdletCases.Script(runspace, "ConvertTo-QuietJson $quietEventDelivery -MaxItems 2 -MaxOutputBytes 16384 -Tokenizer off").Single())!;
                using var doc = System.Text.Json.JsonDocument.Parse(json);
                var events = doc.RootElement.GetProperty("Events");
                Require(events.GetArrayLength() == 2 && events[0].GetProperty("Type").GetString() == "Item" && events[0].GetProperty("Data").GetString() == "a" && events[1].GetProperty("Data").GetString() == "b", "Delivered event prefix changed: " + json);
                Require(doc.RootElement.GetProperty("Truncation").GetProperty("Applied").GetBoolean(), "Event omissions were hidden");
                Require(((IEnumerable)Member(result, "Events")!).Cast<object>().Count() == 3, "Delivery mutated the local events");
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-emit-delivery; $global:quietEventDelivery=$null"); }
            return Task.CompletedTask;
        });

        await run("-MaxLines without -UI and a non-positive -MaxLines are both rejected before any Ui surface is constructed", () =>
        {
            ExpectFailure(() => DeliveryCmdletCases.Script(runspace, "param($path) $o=Read-QuietArguments @('-AsObject','-MaxLines',3,$path); Invoke-QuietCall $o", path), "-MaxLines without -UI was accepted");
            foreach (int bad in new[] { 0, -1, -1000 })
                ExpectFailure(() => DeliveryCmdletCases.Script(runspace, "param($path,$depth) $o=Read-QuietArguments @('-AsObject','-UI','-MaxLines',$depth,$path); Invoke-QuietCall $o", path, bad), "Non-positive -MaxLines " + bad + " was accepted");
            Require(QuietCallState.Depth == 0, "Call stack leaked after -MaxLines rejections");
            return Task.CompletedTask;
        });

        await run("invocation modes resolve prompt and explicit overrides independently of execution", () =>
        {
            string directory = Directory.GetCurrentDirectory();
            InvocationPolicy ParseMode(bool prompt, params object[] options) =>
                (InvocationPolicy)ReadQuietArgumentsCommand.Parse([.. options, "dotnet", "--version"], directory, directory, prompt)["InvocationPolicy"]!;
            Require(ParseMode(true) == new InvocationPolicy("User", 1, InvocationDelivery.Yaml), "Interactive default");
            Require(ParseMode(false) == new InvocationPolicy("Script", null, InvocationDelivery.Object), "Script default");
            Require(ParseMode(true, "-MoDe", "aGeNt") == new InvocationPolicy("Agent", null, InvocationDelivery.Json), "Agent default or case");
            Require(ParseMode(false, "-Mode", "User", "-MaxLines", 3, "-AsJson") == new InvocationPolicy("User", 3, InvocationDelivery.Json), "User override");
            Require(ParseMode(false, "-Mode", "User", "-UI:False", "-AsObject") == new InvocationPolicy("User", null, InvocationDelivery.Object), "User UI override");
            Require(ParseMode(true, "-Mode", "Agent", "-UI", "-AsYaml") == new InvocationPolicy("Agent", 1, InvocationDelivery.Yaml), "Agent override");
            Require(ParseMode(true, "-Mode", "Script", "-AsYaml") == new InvocationPolicy("Script", null, InvocationDelivery.Yaml), "Script override");
            ExpectFailure(() => ParseMode(true, "-Mode", "Agent", "-AsObject"), "Agent object delivery was accepted");
            ExpectFailure(() => ParseMode(true, "-Mode", "User", "-UI:False", "-MaxLines", 4), "Disabled UI accepted MaxLines");
            var random = new Random(Seed);
            for (int i = 0; i < 96; i++)
            {
                string invalid = "invalid-" + random.Next();
                ExpectFailure(() => ParseMode(random.Next(2) == 0, "-Mode", invalid), "Unsupported mode was accepted: " + invalid);
            }
            return Task.CompletedTask;
        });

        await run("stream callbacks receive the same event in order including the final record and skip PTY", () =>
        {
            var runtime = new QuietRuntime { Mode = "Agent", ArgvString = "dotnet --version", Data = new List<string>() };
            runtime.Request["OnOutput"] = ScriptBlock.Create("param($e,$r) $r.Data.Add('all:'+$e.Stream+':'+$e.Text); $r.State = $e");
            runtime.Request["OnStdOut"] = ScriptBlock.Create("param($e,$r) if(![object]::ReferenceEquals($e,$r.State)){throw 'EventChanged'}; $r.Data.Add('out:'+$e.Text)");
            runtime.Request["OnStdErr"] = ScriptBlock.Create("param($e,$r) if($r.Mode -cne 'Agent' -or $r.ArgvString -cne 'dotnet --version'){throw 'ContextChanged'}; $r.Data.Add('err:'+$e.Bytes[0])");
            runtime.Request["StdOutEncoding"] = "Utf8";
            runtime.Request["StdErrEncoding"] = "Bytes";
            runtime.Request["RecordDelimiter"] = "LF";
            runtime.Request["MaxRecordBytes"] = 256;
            DeliveryCmdletCases.Script(runspace, "param($r) $null=$r.StreamBlock('stdout',[byte[]](97,10,98)); $null=$r.StreamBlock('stderr',[byte[]](99)); $null=$r.StreamBlock('terminal',[byte[]](116,10)); $r.CompleteStreams()", runtime);
            Require(runtime.AnalysisComplete, "Stream callback failed: " + string.Join(", ", runtime.Errors.Cast<Hashtable>().Select(error => error["Message"])));
            Require(((List<string>)runtime.Data).SequenceEqual(["all:stdout:a", "out:a", "all:stderr:", "err:99", "all:terminal:t", "all:stdout:b", "out:b"]), "Wrong callback order, stream or framing");

            runtime.Request["OnOutput"] = ScriptBlock.Create("throw 'StopAtGeneralCallback'");
            runtime.Request["OnComplete"] = ScriptBlock.Create("param($r) $r.Data.Add('complete')");
            DeliveryCmdletCases.Script(runspace, "param($r) $null=$r.StreamBlock('stderr',[byte[]](100)); $null=$r.StreamBlock('stderr',[byte[]](101)); $r.CompleteAnalysis()", runtime);
            Require(!runtime.AnalysisComplete && runtime.Errors.Count == 1 && ((List<string>)runtime.Data).Count == 8 && ((List<string>)runtime.Data)[^1] == "complete", "Callback failure skipped completion or allowed a later stream callback");
            Require((string)((Hashtable)runtime.Errors[0])["Message"]! == "StopAtGeneralCallback", "The general callback's failure was named after a stream: " + ((Hashtable)runtime.Errors[0])["Message"]);
            var named = new QuietRuntime();
            named.Request["OnStdOut"] = ScriptBlock.Create("throw 'StopAtStdOut'");
            DeliveryCmdletCases.Script(runspace, "param($r) $null=$r.StreamBlock('stdout',[byte[]](97))", named);
            Require((string)((Hashtable)named.Errors.Single())["Message"]! == "OnStdOut: StopAtStdOut", "A stream callback's failure lost its name: " + ((Hashtable)named.Errors.Single())["Message"]);
            return Task.CompletedTask;
        });

        await run("display command preserves exact vectors and PowerShell quote boundaries (seeded)", () =>
        {
            Require(NativeCommandLine.Display(new Hashtable { ["FilePath"] = "dotnet", ["ArgumentList"] = new[] { "--version" } }) == "dotnet --version", "Plain command spelling");
            int reads = 0;
            IEnumerable<object> ReadOnce()
            {
                Require(++reads == 1, "Argument vector was enumerated again");
                yield return "";
                yield return 42;
            }
            string directory = Directory.GetCurrentDirectory();
            Hashtable parsed = ReadQuietArgumentsCommand.Parse(["-FilePath", "dotnet", "-ArgumentList", ReadOnce()], directory, directory);
            Require(NativeCommandLine.Display(parsed) == "dotnet '' 42"
                && NativeCommandLine.Arguments(parsed["ArgumentList"]).SequenceEqual(["", "42"]) && reads == 1,
                "Display and launch must use the same normalized arguments");
            var random = new Random(Seed);
            string[] alphabet = ["é", "漢", "🙂", " ", "'", "’", "$", "`", "\n", "\\", "x"];
            for (int trial = 0; trial < 96; trial++)
            {
                string[] vector = ["", "leading space", "a'b", .. Enumerable.Range(0, random.Next(0, 7)).Select(_ => "x" + string.Concat(Enumerable.Range(0, random.Next(1, 10)).Select(_ => alphabet[random.Next(alphabet.Length)])))];
                string display = NativeCommandLine.Display(new Hashtable { ["FilePath"] = "a path/dotnet", ["ArgumentList"] = vector })!;
                var ast = System.Management.Automation.Language.Parser.ParseInput("probe " + display, out _, out var errors);
                var command = (System.Management.Automation.Language.CommandAst)ast.Find(node => node is System.Management.Automation.Language.CommandAst, false)!;
                var actual = command.CommandElements.Skip(1).OfType<System.Management.Automation.Language.StringConstantExpressionAst>().Select(element => element.Value);
                Require(errors.Length == 0 && actual.SequenceEqual(vector.Prepend("a path/dotnet")), "Display argument changed in trial " + trial);
            }
            return Task.CompletedTask;
        });
    }

    /// <summary>Creates a directory link, returning false when the platform or privileges forbid it.</summary>
    /// <param name="link">Path of the link to create.</param>
    /// <param name="target">Existing directory the link points to.</param>
    private static bool TryLink(string link, string target)
    {
        try
        {
            if (OperatingSystem.IsWindows())
            {
                using Process? process = Process.Start(new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{link}\" \"{target}\"") { CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true });
                process?.WaitForExit();
                return Directory.Exists(link);
            }
            Directory.CreateSymbolicLink(link, target);
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException) { return false; }
    }

    /// <summary>Registers an inert handler whose Execute script block receives the runtime as $rt.</summary>
    private static void Register(Runspace runspace, string id, string binary, string execute) =>
        DeliveryCmdletCases.Script(runspace, $"Register-QuietHandler '{id}' @{{Binary='{binary}';VersionRange='*';TestVersion={{param($v) $true}};Probe={{'1.0'}};Execute={{param($rt) {execute}}}}}");

    /// <summary>Invokes the compiled call with an options hashtable merged over the required defaults.</summary>
    private static object Call(Runspace runspace, string filePath, string options) =>
        DeliveryCmdletCases.Script(runspace, "param($path) $o = " + options + "; $o.FilePath = $path; if(!$o.ContainsKey('Environment')){$o.Environment=@{}}; if(!$o.ContainsKey('AsObject')){$o.AsObject=$true}; Invoke-QuietCall $o", filePath).Single();

    private static Runspace? shared;

    private static string Dump(object result)
    {
        var errors = Member(result, "Error") is IEnumerable list ? string.Join(";", list.Cast<object>().Select(e => Text(e, "Code") + ":" + Text(e, "Message"))) : "";
        var execution = Member(result, "Execution");
        return $"Outcome={Text(result, "Outcome")} Data={Text(result, "Data")} Errors=[{errors}] Execution={(execution is null ? "null" : Text(execution, "State"))}";
    }

    /// <summary>Unwraps scalars but keeps property-bearing objects (results, snapshots) intact.</summary>
    private static object? Plain(object? value) => value is PSObject { BaseObject: PSCustomObject } ? value : QuietRuntime.Unwrap(value);

    private static object? Member(object? container, string name)
    {
        if (container is null) return null;
        object baseObject = container is PSObject wrapped ? wrapped.BaseObject : container;
        if (baseObject is IDictionary dictionary) return Plain(dictionary.Contains(name) ? dictionary[name] : null);
        return Plain(PSObject.AsPSObject(container).Properties[name]?.Value ?? PropertyReader.Get(container, name));
    }

    private static string Text(object? container, string name) => Convert.ToString(Member(container, name), System.Globalization.CultureInfo.InvariantCulture) ?? "";

    private static void ExpectFailure(Action action, string message)
    {
        try { action(); }
        catch (Exception) { return; }
        throw new InvalidOperationException(message);
    }

    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
