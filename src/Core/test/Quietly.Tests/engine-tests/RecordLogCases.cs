using System.Collections;
using System.Diagnostics;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text;
using Quietly;
using Quietly.Cmdlets;

/// <summary>A stream that keeps what a log appends, counts the calls and fails on request.</summary>
internal sealed class LogProbe : MemoryStream
{
    /// <summary>Failure of the next appends; null lets them through.</summary>
    internal Exception? WriteError { get; set; }
    /// <summary>Failure of the next flushes; null lets them through.</summary>
    internal Exception? FlushError { get; set; }
    /// <summary>Failure of the close; null lets it through.</summary>
    internal Exception? CloseError { get; set; }
    /// <summary>Appends attempted.</summary>
    internal int Writes { get; private set; }
    /// <summary>Flushes attempted.</summary>
    internal int Flushes { get; private set; }

    /// <summary>What was appended, as text.</summary>
    internal string Text => Encoding.UTF8.GetString(ToArray());

    /// <inheritdoc />
    public override void Write(ReadOnlySpan<byte> buffer)
    {
        Writes++;
        if (WriteError is not null) throw WriteError;
        base.Write(buffer);
    }

    /// <inheritdoc />
    public override void Flush()
    {
        Flushes++;
        if (FlushError is not null) throw FlushError;
    }

    /// <inheritdoc />
    protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        if (CloseError is not null) throw CloseError;
    }
}

/// <summary>The log of a call: the path it accepts, the file it opens, the bytes it appends for each framing and the one report of a failed write.</summary>
internal static class RecordLogCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("a log file is named by a path that is no directory, relative to the caller", () =>
        {
            string directory = Path.Combine(Path.GetTempPath(), "quiet-log-" + Guid.NewGuid().ToString("N"));
            foreach (string refused in new[] { "", " ", "\t", "a\0b", "logs/", "logs" + Path.DirectorySeparatorChar })
                Require(Code(() => RecordLog.Resolve(refused, directory)) == "InvalidLogFile: name a file.", "A log file named <" + refused.Replace("\0", "NUL", StringComparison.Ordinal) + ">: " + Code(() => RecordLog.Resolve(refused, directory)));
            Require(RecordLog.Resolve("logs/my.log", directory) == Path.Combine(directory, "logs", "my.log"), "A relative log file: " + RecordLog.Resolve("logs/my.log", directory));
            Require(RecordLog.Resolve("../my.log", directory) == Path.Combine(Path.GetDirectoryName(directory)!, "my.log"), "A log file beside the caller: " + RecordLog.Resolve("../my.log", directory));
            string absolute = Path.Combine(directory, "absolute.log");
            Require(RecordLog.Resolve(absolute, Path.GetTempPath()) == absolute, "An absolute log file moved: " + RecordLog.Resolve(absolute, Path.GetTempPath()));
            return Task.CompletedTask;
        });

        await run("a log file is created, then appended to, lets readers follow it and is released; a directory, a missing parent, a link and a held file are refused", () =>
        {
            string root = Path.Combine(Path.GetTempPath(), "quiet-log-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            try
            {
                string path = Path.Combine(root, "my.log");
                using (RecordLog created = RecordLog.Open(path))
                {
                    created.Text("a", "\n");
                    created.Flush();
                    using var reader = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
                    Require(reader.Length == 2 && created.Failure is null, "A reader did not see the flushed record: " + reader.Length + " " + created.Failure);
                }
                // An exclusive open succeeds only once the log let the file go.
                using (var held = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
                {
                    string busy = Code(() => RecordLog.Open(path).Dispose());
                    Require(busy.StartsWith("LogFileWriteFailed: ", StringComparison.Ordinal) && busy.Length > "LogFileWriteFailed: ".Length, "A held log file: " + busy);
                }
                using (RecordLog appended = RecordLog.Open(path)) appended.Text("b", "");
                Require(File.ReadAllText(path) == "a\nb", "A second call replaced the log: " + File.ReadAllText(path));

                Require(Code(() => RecordLog.Open(root).Dispose()) == "InvalidLogFile: name a file.", "A directory as log file: " + Code(() => RecordLog.Open(root).Dispose()));
                string orphan = Path.Combine(root, "absent", "my.log");
                Require(Code(() => RecordLog.Open(orphan).Dispose()) == "LogFileParentMissing" && !Directory.Exists(Path.Combine(root, "absent")), "A log file without its directory: " + Code(() => RecordLog.Open(orphan).Dispose()));
                string target = Path.Combine(root, "target"), link = Path.Combine(root, "link");
                Directory.CreateDirectory(target);
                // Where the platform or the privileges forbid linking, there is nothing to verify.
                if (TryLink(link, target))
                {
                    Require(Code(() => RecordLog.Open(Path.Combine(link, "my.log")).Dispose()) == "LogFileLinkRejected", "A log file behind a link: " + Code(() => RecordLog.Open(Path.Combine(link, "my.log")).Dispose()));
                    Require(!Directory.EnumerateFileSystemEntries(target).Any(), "A refused log file was created through the link");
                }
            }
            finally { Directory.Delete(root, true); }
            return Task.CompletedTask;
        });

        await run("a log appends text, records and bytes exactly, stops at its first failure and closes without throwing", () =>
        {
            var exact = new LogProbe();
            var log = new RecordLog(exact);
            log.Text("é1", "\r\n");
            log.Record([1, 2], 0);
            log.Bytes([9]);
            log.Text("", "");
            Require(exact.ToArray().SequenceEqual(new byte[] { 0xC3, 0xA9, 0x31, 0x0D, 0x0A, 1, 2, 0, 9 }) && log.Failure is null, "Appended bytes: " + Convert.ToHexString(exact.ToArray()));
            log.Flush();
            Require(exact.Flushes == 1 && log.Failure is null, "A flush was not handed on");
            log.Dispose();
            Require(!exact.CanWrite, "A closed log left its stream open");

            foreach (Exception failure in new Exception[] { new IOException("disk full"), new UnauthorizedAccessException("denied") })
            {
                var full = new LogProbe { WriteError = failure };
                var stopped = new RecordLog(full);
                stopped.Bytes([1]);
                Require(stopped.Failure == failure.Message && full.Writes == 1, "A failed append: " + stopped.Failure);
                // The stream would accept the next append, and a later failure would have another message: the log stays stopped on the first.
                full.WriteError = null;
                full.FlushError = new IOException("later");
                stopped.Record([2], 0);
                stopped.Text("x", "\n");
                stopped.Flush();
                Require(stopped.Failure == failure.Message && full.Writes == 1 && full.Flushes == 0 && full.Length == 0, "A stopped log went on: " + full.Writes + " " + full.Flushes);

                var unflushed = new LogProbe { FlushError = failure };
                var pending = new RecordLog(unflushed);
                pending.Bytes([1]);
                pending.Flush();
                pending.Flush();
                Require(pending.Failure == failure.Message && unflushed.Flushes == 1, "A failed flush: " + pending.Failure + " " + unflushed.Flushes);

                new RecordLog(new LogProbe { CloseError = failure }).Dispose();
            }
            // Only a failure of the file stops the log quietly: a misuse of the stream is a defect and is thrown.
            var misused = new RecordLog(new LogProbe { WriteError = new NotSupportedException("misuse") });
            try { misused.Bytes([1]); throw new Exception("A defect was recorded as a failed write"); }
            catch (NotSupportedException) { }
            return Task.CompletedTask;
        });

        await run("a runtime logs each framing with the terminators the tool wrote, in the order the blocks arrived", () =>
        {
            var (lines, linesLog) = Logged(("RecordDelimiter", "LF"));
            lines.StreamBlock("stdout", Bytes("a\r"));
            lines.StreamBlock("stdout", Bytes("\nb\nc\r"));
            Require(linesLog.Text == "a\r\nb\n" && linesLog.Flushes == 0, "LF records before the end: " + Shown(linesLog));
            lines.CompleteStreams();
            Require(linesLog.Text == "a\r\nb\nc\r" && linesLog.Flushes == 1 && lines.Errors.Count == 0, "LF records: " + Shown(linesLog));

            var (pairs, pairsLog) = Logged(("RecordDelimiter", "CRLF"));
            pairs.StreamBlock("stdout", Bytes("a\nb\r\nc"));
            Require(pairsLog.Text == "a\nb\r\n", "CRLF records before the end: " + Shown(pairsLog));
            pairs.CompleteStreams();
            Require(pairsLog.Text == "a\nb\r\nc", "CRLF records: " + Shown(pairsLog));

            var (split, splitLog) = Logged(("RecordByte", 0));
            split.StreamBlock("stdout", Bytes("a\0b\0"));
            split.CompleteStreams();
            Require(splitLog.Text == "a\0b\0" && splitLog.Writes == 4, "Text records on a byte: " + Shown(splitLog) + " " + splitLog.Writes);

            // Without framing the log holds the decoded chunks: a character cut by a block arrives with the next one.
            var (chunks, chunksLog) = Logged();
            chunks.StreamBlock("stdout", [0x61, 0xC3]);
            Require(chunksLog.Text == "a", "A cut character was logged: " + Shown(chunksLog));
            chunks.StreamBlock("stdout", [0xA9]);
            chunks.StreamBlock("stderr", Bytes("e"));
            chunks.CompleteStreams();
            Require(chunksLog.Text == "aée", "Text chunks: " + Shown(chunksLog));

            var (raw, rawLog) = Logged(("StdOutEncoding", "Bytes"), ("StdErrEncoding", "Bytes"));
            raw.StreamBlock("stdout", [0xFF, 0x00]);
            raw.StreamBlock("stderr", [0x0A]);
            raw.CompleteStreams();
            Require(Shown(rawLog) == "FF000A", "Byte blocks: " + Shown(rawLog));

            var (records, recordsLog) = Logged(("StdOutEncoding", "Bytes"), ("StdErrEncoding", "Bytes"), ("RecordByte", 0));
            records.StreamBlock("stdout", [1, 0, 2]);
            records.StreamBlock("stderr", [7]);
            records.StreamBlock("stdout", [3, 0, 4]);
            Require(Shown(recordsLog) == "0100020300", "Byte records before the end: " + Shown(recordsLog));
            records.CompleteStreams();
            Require(Shown(recordsLog) == "01000203000407", "Byte records: " + Shown(recordsLog));

            var (mixed, mixedLog) = Logged(("RecordDelimiter", "LF"));
            mixed.StreamBlock("stdout", Bytes("o1\n"));
            mixed.StreamBlock("stderr", Bytes("e1\r\n"));
            mixed.StreamBlock("stdout", Bytes("o2\n"));
            mixed.CompleteStreams();
            Require(mixedLog.Text == "o1\ne1\r\no2\n", "Both streams: " + Shown(mixedLog));

            // A block that is no UTF-8 reaches neither the callbacks nor the log.
            var (invalid, invalidLog) = Logged();
            Require(invalid.StreamBlock("stdout", [0xFF]) is null && invalidLog.Writes == 0 && !invalid.AnalysisComplete, "An undecodable block was logged");
            return Task.CompletedTask;
        });

        await run("a runtime logs nothing once its analysis failed, flushes after each native block and reports a failed log once", () =>
        {
            WithRunspace(() =>
            {
                // The first record is logged before the callback that fails on it; nothing follows.
                var (lines, linesLog) = Logged(("RecordDelimiter", "LF"), ("OnOutput", ScriptBlock.Create("param($e,$r) throw 'stop'")));
                lines.StreamBlock("stdout", Bytes("a\nb\nc\n"));
                lines.StreamBlock("stdout", Bytes("d\ne"));
                lines.CompleteStreams();
                Require(linesLog.Text == "a\n" && !lines.AnalysisComplete && Phases(lines) == "OutputCallbackFailed/Output", "Text after a failed analysis: " + Shown(linesLog) + " " + Phases(lines));
                var (records, recordsLog) = Logged(("StdOutEncoding", "Bytes"), ("RecordByte", 0), ("OnOutput", ScriptBlock.Create("param($e,$r) throw 'stop'")));
                records.StreamBlock("stdout", [1, 0, 2, 0, 3]);
                records.CompleteStreams();
                Require(Shown(recordsLog) == "0100", "Bytes after a failed analysis: " + Shown(recordsLog));
            });

            EngineReply Block(byte value) => new(new { Data = new { Completed = false, Stream = "stdout", Execution = (object?)null } }, [value]);
            var replies = new Queue<EngineReply>([Block(65), Block(66), Block(67), new EngineReply(new { Data = new { Completed = true, Execution = (object?)null } }, [])]);
            var probe = new LogProbe();
            var live = new QuietRuntime { InvocationId = "i", Lifecycle = "Running", Request = new Hashtable { ["StdOutEncoding"] = "Bytes" }, Exchange = (_, _) => replies.Dequeue(), Log = new RecordLog(probe) };
            Require(live.ReadEvent() is not null && probe.Text == "A" && probe.Flushes == 1 && !live.LogFailed && live.Errors.Count == 0, "A logged block: " + Shown(probe) + " " + probe.Flushes);
            probe.WriteError = new IOException("disk full");
            Require(live.ReadEvent() is not null && live.LogFailed && Phases(live) == "LogFileWriteFailed/LogFile" && Message(live) == "disk full" && live.AnalysisComplete, "A failed log: " + Phases(live) + " " + Message(live));
            // The call goes on reading: the tool is drained and the failure is not repeated.
            Require(live.ReadEvent() is not null && live.ReadEvent() is null && live.Completed, "A failed log stopped the reading");
            live.CompleteStreams();
            Require(live.Errors.Count == 1 && probe.Text == "A" && probe.Flushes == 1, "A failed log was reported again: " + Phases(live));

            // The last record of a stream is flushed with the end of the streams, where a flush alone can fail.
            var (tail, tailLog) = Logged(("RecordDelimiter", "LF"));
            tailLog.FlushError = new IOException("no room");
            tail.StreamBlock("stdout", Bytes("a"));
            Require(!tail.LogFailed && tailLog.Writes == 0, "An unfinished record was logged");
            tail.CompleteStreams();
            Require(tail.LogFailed && tailLog.Text == "a" && Phases(tail) == "LogFileWriteFailed/LogFile" && Message(tail) == "no room", "A failed last flush: " + Phases(tail));

            // A call without a log has nothing to flush or to report.
            var silent = new QuietRuntime { Request = new Hashtable { ["StdOutEncoding"] = "Bytes" } };
            silent.StreamBlock("stdout", [1]);
            silent.CompleteStreams();
            Require(!silent.LogFailed && silent.Errors.Count == 0 && silent.Log is null, "A call without a log reported one");
            return Task.CompletedTask;
        });
    }

    /// <summary>A runtime of two text streams that logs to a probe.</summary>
    /// <param name="options">Request options that replace or complete the defaults.</param>
    private static (QuietRuntime Runtime, LogProbe Log) Logged(params (string Key, object Value)[] options)
    {
        var probe = new LogProbe();
        var request = new Hashtable { ["StdOutEncoding"] = "Utf8", ["StdErrEncoding"] = "Utf8", ["MaxRecordBytes"] = 64 };
        foreach (var (key, value) in options) request[key] = value;
        return (new QuietRuntime { Request = request, Log = new RecordLog(probe) }, probe);
    }

    /// <summary>UTF-8 bytes of a text.</summary>
    private static byte[] Bytes(string text) => Encoding.UTF8.GetBytes(text);

    /// <summary>What a probe received, as hexadecimal digits.</summary>
    private static string Shown(LogProbe probe) => Convert.ToHexString(probe.ToArray());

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

    /// <summary>The message of an invalid-operation failure, or an empty text when the action succeeds.</summary>
    private static string Code(Action action)
    {
        try { action(); return ""; }
        catch (InvalidOperationException error) { return error.Message; }
    }

    /// <summary>Comma-joined code/phase pairs of the runtime errors.</summary>
    private static string Phases(QuietRuntime runtime) => string.Join(",", runtime.Errors.Select(error => ((Hashtable)error)["Code"] + "/" + ((Hashtable)error)["Phase"]));

    /// <summary>The message of the first runtime error.</summary>
    private static string Message(QuietRuntime runtime) => runtime.Errors.Count == 0 ? "" : (string)((Hashtable)runtime.Errors[0])["Message"]!;

    /// <summary>Runs an action with a full-language default runspace for script block callbacks.</summary>
    private static void WithRunspace(Action action)
    {
        Runspace? previous = Runspace.DefaultRunspace;
        InitialSessionState state = InitialSessionState.Create();
        state.LanguageMode = PSLanguageMode.FullLanguage;
        using Runspace runspace = RunspaceFactory.CreateRunspace(state);
        runspace.Open();
        Runspace.DefaultRunspace = runspace;
        try { action(); }
        finally { Runspace.DefaultRunspace = previous; }
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
