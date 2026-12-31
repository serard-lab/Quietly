using System.Collections;
using System.Management.Automation;
using Quietly.Cmdlets;
using static RuntimeRedactionCases;

/// <summary>Output handlers in a runtime: the pipeline each framed record goes through, what a redaction masks of it, and what a failure leaves.</summary>
internal static class RuntimeOutputHandlerCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("each record goes through the output handlers of its stream in order, each on what the one before produced, with the record as Core framed it", () =>
        {
            WithRunspace(() =>
            {
                var (runtime, log) = Redacting("param($e,$r)", null, ("Redact", null));
                Require(runtime.OutputHandlers.Length == 0, "A call without output handlers names some");
                runtime.OutputStages =
                [
                    // Changing the event it received changes nothing for the next handler: only what a handler returns does.
                    Stage("A", "param($e,$r) $r.Data.Add('A:' + $e.Stream + '/' + $e.Kind + '/' + $e.Text + '/' + ($null -eq $e.Bytes) + '/' + ($null -eq $e.ByteCount) + '/' + $e.Original.Text + '/' + $e.State.Count); $e.Text = 'mutated'; $e.Original.Text.ToUpperInvariant()", null),
                    Stage("B", "param($e,$r) $e.State['n'] = 1 + [int]$e.State['n']; $r.Data.Add('B:' + $e.Text + '/' + $e.Original.Text + '/' + $e.State['n'])", "param($e,$r) $r.Data.Add('Be:' + $e.Stream + '/' + $e.Text + '/' + $e.Original.Text + '/' + $e.State['n']); 'err:' + $e.Text"),
                    Stage("C", "param($e,$r) $r.Data.Add('C:' + $e.Text + '/' + $e.Original.Text + '/' + $e.State.Count + '/' + ($r.OutputHandlers -join ',')); $e.Text + '!'", null),
                ];
                Require(runtime.OutputHandlers.SequenceEqual(["A", "B", "C"]), "The output handlers of a call: " + string.Join(",", runtime.OutputHandlers));
                runtime.StreamBlock("stdout", Bytes("alpha\nbe"));
                runtime.StreamBlock("stderr", Bytes("oops\n"));
                runtime.StreamBlock("stdout", Bytes("ta\n"));
                // A terminal is neither stream: no handler reads it.
                runtime.StreamBlock("terminal", Bytes("tty\n"));
                runtime.CompleteStreams();
                string[] expected =
                [
                    "A:stdout/Text/alpha/True/True/alpha/0", "B:ALPHA/alpha/1", "C:ALPHA/alpha/0/A,B,C", "stdout=ALPHA!",
                    "Be:stderr/oops/oops/1", "stderr=err:oops",
                    "A:stdout/Text/beta/True/True/beta/0", "B:BETA/beta/2", "C:BETA/beta/0/A,B,C", "stdout=BETA!",
                    "terminal=tty",
                ];
                Require(Data(runtime).SequenceEqual(expected) && runtime.AnalysisComplete && runtime.Errors.Count == 0, "Records through three handlers: " + string.Join("#", Data(runtime)));
                Require(log.Text == "ALPHA!\nerr:oops\nBETA!\ntty\n", "The log of rewritten records: " + log.Text);

                // A handler that returns nothing, or null, leaves the record; an empty text is a record.
                var (quiet, quietLog) = Redacting("param($e,$r)", null, ("Redact", null));
                quiet.OutputStages = [Stage("none", "param($e,$r)", null), Stage("null", "param($e,$r) $null", null), Stage("empty", "param($e,$r) if ($e.Text -eq 'drop') { '' }", null)];
                quiet.StreamBlock("stdout", Bytes("keep\ndrop\n"));
                Require(Data(quiet).SequenceEqual(["stdout=keep", "stdout="]) && quietLog.Text == "keep\n\n" && quiet.AnalysisComplete, "Records left as they were: " + string.Join("#", Data(quiet)));

                // The time a handler takes is callback time of the call.
                var (slow, _) = Redacting("param($e,$r)", null, ("Redact", null), ("OnOutput", null));
                slow.OutputStages = [Stage("slow", "param($e,$r) [Threading.Thread]::Sleep(30)", null)];
                slow.StreamBlock("stdout", Bytes("x\n"));
                Require(slow.CallbackMs >= 20, "The time of an output handler: " + slow.CallbackMs);
            });
            return Task.CompletedTask;
        });

        await run("a redacted call masks what an output handler produces before the next handler, the redaction callbacks, the log and the output read it", () =>
        {
            WithRunspace(() =>
            {
                var (runtime, log) = Redacting("param($e,$r) $r.Data.Add('R:' + $e.Text)");
                runtime.Redact("Stéphane", "name");
                runtime.OutputStages =
                [
                    Stage("decode", "param($e,$r) [uri]::UnescapeDataString($e.Text)", null),
                    Stage("next", "param($e,$r) $r.Data.Add('N:' + $e.Text + '/' + $e.Original.Text)", null),
                ];
                runtime.StreamBlock("stdout", Bytes("name=St%C3%A9phane\nplain\n"));
                runtime.CompleteStreams();
                string[] expected = ["N:name=[REDACTED:name]/name=St%C3%A9phane", "R:name=[REDACTED:name]", "stdout=name=[REDACTED:name]", "N:plain/plain", "R:plain", "stdout=plain"];
                Require(Data(runtime).SequenceEqual(expected) && runtime.AnalysisComplete, "Decoded text records: " + string.Join("#", Data(runtime)));
                Require(log.Text == "name=[REDACTED:name]\nplain\n" && runtime.Redactions == 1 && runtime.Redaction!.Registry.Replacements == 1 && runtime.Redaction.Records == 2,
                    "The log and the counts of decoded records: " + log.Text + " " + runtime.Redactions + " " + runtime.Redaction!.Registry.Replacements);

                // A byte record is rewritten as bytes, and masked the same way.
                var (bytes, bytesLog) = Redacting("param($e,$r) $r.Data.Add('R:' + $e.Text)", null, ("StdOutEncoding", "Bytes"), ("RecordDelimiter", null), ("RecordByte", 0),
                    ("OnOutput", ScriptBlock.Create("param($e,$r) $r.Data.Add('O:' + [Text.Encoding]::UTF8.GetString($e.Bytes))")));
                bytes.Redact("Stéphane", "name");
                bytes.OutputStages = [Stage("decode", "param($e,$r) $r.Data.Add('K:' + $e.Kind + '/' + $e.ByteCount + '/' + $e.Bytes.Length + '/' + ($null -eq $e.Text) + '/' + $e.Original.ByteCount); ,[Text.Encoding]::UTF8.GetBytes([uri]::UnescapeDataString([Text.Encoding]::UTF8.GetString($e.Bytes)))", null)];
                bytes.StreamBlock("stdout", Bytes("St%C3%A9phane\0x\0"));
                bytes.CompleteStreams();
                string[] records = ["K:Bytes/13/13/True/13", "R:[REDACTED:name]", "O:[REDACTED:name]", "K:Bytes/1/1/True/1", "R:x", "O:x"];
                Require(Data(bytes).SequenceEqual(records) && bytes.AnalysisComplete && bytes.Redactions == 1, "Decoded byte records: " + string.Join("#", Data(bytes)));
                Require(bytesLog.Text == "[REDACTED:name]\0x\0", "The log of decoded byte records: " + bytesLog.Text);
            });
            return Task.CompletedTask;
        });

        await run("an output handler that fails, or returns something that is no record of its kind, stops the analysis and its record reaches nothing", () =>
        {
            WithRunspace(() =>
            {
                (string Handler, string Message)[] failures =
                [
                    ("param($e,$r) throw 'boom ' + $e.Text", "bad: boom alpha"),
                    ("param($e,$r) 42", "bad: OutputHandlerMustReturnOneRecord"),
                    ("param($e,$r) ,[byte[]]@(1)", "bad: OutputHandlerMustReturnOneRecord"),
                    ("param($e,$r) 'a'; 'b'", "bad: CallbackUnexpectedOutput"),
                ];
                foreach (var (handler, message) in failures)
                {
                    var (runtime, log) = Redacting("param($e,$r)", null, ("Redact", null));
                    runtime.OutputStages = [Stage("bad", handler, null), Stage("after", "param($e,$r) $r.Data.Add('after')", null)];
                    runtime.StreamBlock("stdout", Bytes("alpha\nbeta\n"));
                    runtime.CompleteStreams();
                    Require(!runtime.AnalysisComplete && Phases(runtime) == "OutputHandlerFailed/Output" && Message(runtime) == message, "A failed handler <" + handler + ">: " + Phases(runtime) + " " + Message(runtime));
                    Require(Data(runtime).Count == 0 && log.Text == "", "A record reached something after its handler failed: " + string.Join("#", Data(runtime)) + " " + log.Text);
                }

                // A byte record takes bytes: a text is no record of its kind.
                var (bytes, _) = Redacting("param($e,$r)", null, ("Redact", null), ("StdOutEncoding", "Bytes"), ("RecordDelimiter", null), ("RecordByte", 0));
                bytes.OutputStages = [Stage("bad", "param($e,$r) 'text'", null)];
                bytes.StreamBlock("stdout", Bytes("a\0"));
                Require(!bytes.AnalysisComplete && Message(bytes) == "bad: OutputHandlerMustReturnOneRecord" && Data(bytes).Count == 0, "A text for a byte record: " + Message(bytes));

                // Under a redaction the message of a handler could quote a value it decoded: only where it failed is told.
                var (redacted, redactedLog) = Redacting("param($e,$r) $r.Data.Add('R:' + $e.Text)");
                redacted.OutputStages = [Stage("bad", "param($e,$r) throw 'boom ' + $e.Text", null)];
                redacted.StreamBlock("stdout", Bytes("alpha\n"));
                redacted.CompleteStreams();
                Require(!redacted.AnalysisComplete && Phases(redacted) == "OutputHandlerFailed/Output" && Message(redacted) == "bad: RuntimeException at script line 1; its message is withheld.", "A failed handler under a redaction: " + Message(redacted));
                Require(Data(redacted).Count == 0 && redactedLog.Text == "" && !redacted.StreamsAnalyzed, "A record reached something after its handler failed under a redaction");
                var (shaped, _) = Redacting("param($e,$r)");
                shaped.OutputStages = [Stage("bad", "param($e,$r) 42", null)];
                shaped.StreamBlock("stdout", Bytes("alpha\n"));
                Require(Message(shaped) == "bad: OutputHandlerMustReturnOneRecord", "A value that is no record under a redaction: " + Message(shaped));
            });
            return Task.CompletedTask;
        });
    }

    /// <summary>An output handler selected for a call, with the blocks of the streams it reads.</summary>
    /// <param name="id">Identity of the handler.</param>
    /// <param name="stdout">Source of its StdOut block, or null for none.</param>
    /// <param name="stderr">Source of its StdErr block, or null for none.</param>
    private static OutputHandlerStage Stage(string id, string? stdout, string? stderr)
    {
        var definition = new Hashtable(StringComparer.Ordinal) { ["Id"] = id };
        if (stdout is not null) definition["StdOut"] = ScriptBlock.Create(stdout);
        if (stderr is not null) definition["StdErr"] = ScriptBlock.Create(stderr);
        return new OutputHandlerStage(id, definition, new Hashtable(StringComparer.Ordinal));
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
