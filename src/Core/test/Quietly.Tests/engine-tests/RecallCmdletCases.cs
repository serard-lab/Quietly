using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Recall selections against a literal oracle, and the recall cmdlets over one in-memory capture.</summary>
internal static class RecallCmdletCases
{
    /// <summary>Registers the cases; each one owns its recall root.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        string directory = Path.Combine(Path.GetTempPath(), "quiet-recall-cmdlets-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            await run("recall selections follow the stream, range, sequence, context and both budgets of a literal oracle", () =>
            {
                var capture = Capture();
                (string Label, Func<RecallSelection> Read, string Expected)[] table =
                [
                    ("all", () => RecallReader.Read(capture, 1, null, 0, long.MaxValue, 0, 20, 4096), "1:stdout:0:aaaa,2:stderr:0:bb,3:stdout:4:cccc,4:stderr:2:dd,5:stdout:8:ee;True"),
                    ("stdout", () => RecallReader.Read(capture, 1, "stdout", 0, long.MaxValue, 0, 20, 4096), "1:stdout:0:aaaa,3:stdout:4:cccc,5:stdout:8:ee;True"),
                    ("range", () => RecallReader.Read(capture, 1, "stdout", 5, 4, 0, 20, 4096), "3:stdout:5:ccc,5:stdout:8:e;True"),
                    ("context", () => RecallReader.Read(capture, 1, "stderr", 2, long.MaxValue, 1, 20, 4096), "3:stdout:4:cccc,4:stderr:2:dd,5:stdout:8:ee;True"),
                    ("sequence", () => RecallReader.Read(capture, 3, null, 0, long.MaxValue, 0, 20, 4096), "3:stdout:4:cccc,4:stderr:2:dd,5:stdout:8:ee;True"),
                    ("events", () => RecallReader.Read(capture, 1, null, 0, long.MaxValue, 0, 2, 4096), "1:stdout:0:aaaa,2:stderr:0:bb;False"),
                    ("bytes", () => RecallReader.Read(capture, 1, null, 0, long.MaxValue, 0, 20, 5), "1:stdout:0:aaaa,2:stderr:0:b;False"),
                    ("no events", () => RecallReader.Read(capture, 1, null, 0, long.MaxValue, 0, 0, 4096), ";False"),
                ];
                foreach (var (label, read, expected) in table)
                {
                    string actual = Render(read());
                    Require(actual == expected, $"{label}: {actual}");
                }
                foreach (var bad in new (long Sequence, string? Stream, long Offset, long Length, int Context, int Events, long Bytes)[]
                    { (0, null, 0, 1, 0, 1, 1), (1, null, -1, 1, 0, 1, 1), (1, null, 0, 0, 0, 1, 1), (1, null, 0, 1, -1, 1, 1), (1, null, 0, 1, 0, -1, 1), (1, null, 0, 1, 0, 1, 0), (1, "other", 0, 1, 0, 1, 1) })
                {
                    try { RecallReader.Read(capture, bad.Sequence, bad.Stream, bad.Offset, bad.Length, bad.Context, bad.Events, bad.Bytes); throw new Exception("Query accepted: " + bad); }
                    catch (ArgumentException error) when (error.Message == "InvalidRecallQuery") { }
                }
                return Task.CompletedTask;
            });

            await run("recall references accept only fully retained ranges of one stream", () =>
            {
                var capture = Capture();
                Require(RecallReader.Reference(capture, "stdout", 0, 10) == new RecallReference(capture.CaptureId, "stdout", 0, 10), "A retained stdout range was refused");
                Require(RecallReader.Reference(capture, "stderr", 1, 2) == new RecallReference(capture.CaptureId, "stderr", 1, 2), "A retained stderr range was refused");
                foreach (var (stream, offset, length) in new[] { ("stdout", 0L, 11L), ("terminal", 0L, 1L), ("stderr", 4L, 1L) })
                {
                    try { RecallReader.Reference(capture, stream, offset, length); throw new Exception($"Reference accepted: {stream} {offset} {length}"); }
                    catch (InvalidOperationException error) when (error.Message == "RecallEvidenceNotRetained") { }
                }
                foreach (var (stream, offset, length) in new[] { ("stdout", -1L, 1L), ("stdout", 0L, 0L), ("other", 0L, 1L) })
                {
                    try { RecallReader.Reference(capture, stream, offset, length); throw new Exception($"Reference accepted: {stream} {offset} {length}"); }
                    catch (ArgumentException error) when (error.Message == "InvalidRecallReference") { }
                }
                return Task.CompletedTask;
            });

            await run("recall cmdlets read, reference, export, import, save and list one capture with stable refusals", () =>
            {
                var state = InitialSessionState.CreateDefault2();
                foreach (var (name, type) in new (string, Type)[] {
                    ("Get-QuietRecall", typeof(GetQuietRecallCommand)), ("New-QuietRecallReference", typeof(NewQuietRecallReferenceCommand)),
                    ("Export-QuietRecall", typeof(ExportQuietRecallCommand)), ("Import-QuietRecall", typeof(ImportQuietRecallCommand)),
                    ("Save-QuietRecall", typeof(SaveQuietRecallCommand)), ("Get-QuietSavedRecall", typeof(GetQuietSavedRecallCommand)) })
                    state.Commands.Add(new SessionStateCmdletEntry(name, type, null));
                using Runspace runspace = RunspaceFactory.CreateRunspace(state);
                runspace.Open();
                var capture = Capture("named");
                var wrapper = new PSObject();
                wrapper.Properties.Add(new PSNoteProperty("Recall", new PSObject(capture)));

                var selection = (RecallSelection)DeliveryCmdletCases.Script(runspace, "param($c) Get-QuietRecall $c -Stream stdout -Offset 5 -ByteCount 4", capture).Single().BaseObject;
                Require(Render(selection) == "3:stdout:5:ccc,5:stdout:8:e;True", "Get-QuietRecall: " + Render(selection));
                Require(((RecallSelection)DeliveryCmdletCases.Script(runspace, "param($c) Get-QuietRecall $c", wrapper).Single().BaseObject).Count == 5, "A wrapped capture was not read");
                var errors = (RecallSelection)DeliveryCmdletCases.Script(runspace, "param($c) Get-QuietRecall $c -Stream stderr", capture).Single().BaseObject;
                Require(Render(errors) == "2:stderr:0:bb,4:stderr:2:dd;True", "The stream filter was ignored: " + Render(errors));
                var reference = DeliveryCmdletCases.Script(runspace, "param($c) New-QuietRecallReference $c stderr 0 4", capture).Single();
                var referenced = (RecallSelection)DeliveryCmdletCases.Script(runspace, "param($c, $r) Get-QuietRecall $c -Stream stdout -Reference $r", capture, reference).Single().BaseObject;
                Require(Render(referenced) == "2:stderr:0:bb,4:stderr:2:dd;True", "A reference did not select its range: " + Render(referenced));
                DeliveryCmdletCases.Expect(runspace, "RecallReferenceCaptureMismatch", "param($c, $r) Get-QuietRecall $c -Reference $r", Capture(), reference);
                DeliveryCmdletCases.Expect(runspace, "RecallCaptureRequired", "Get-QuietRecall 'text'");
                DeliveryCmdletCases.Expect(runspace, "RecallCaptureRequired", "Get-QuietRecall ([pscustomobject]@{Recall='text'})");
                DeliveryCmdletCases.Expect(runspace, "RecallReferenceCaptureMismatch", "param($c) Get-QuietRecall $c -Reference ([pscustomobject]@{Other=1})", capture);
                DeliveryCmdletCases.Expect(runspace, "InvalidRecallReference", "param($c) Get-QuietRecall $c -Reference ([pscustomobject]@{CaptureId=$c.CaptureId})", capture);
                try { RecallCommandSupport.ResolveCapture(null); throw new Exception("A null capture was resolved"); }
                catch (InvalidOperationException error) when (error.Message == "RecallCaptureRequired") { }
                var configuration = QuietSession.Configuration ?? throw new Exception("The session configuration is not loaded");
                object? configuredRoot = configuration.Values["recall.root"];
                try
                {
                    configuration.Values["recall.root"] = Path.Combine(directory, "configured");
                    Require(RecallCommandSupport.ResolveRoot(null, directory) == Path.Combine(directory, "configured"), "The configured recall root was ignored");
                    foreach (object? unset in new object?[] { null, "" })
                    {
                        configuration.Values["recall.root"] = unset;
                        Require(RecallCommandSupport.ResolveRoot(null, directory) == RecallStore.DefaultRoot, "An unset recall root did not fall back to the default: " + unset);
                    }
                }
                finally { configuration.Values["recall.root"] = configuredRoot; }
                DeliveryCmdletCases.Expect(runspace, "RecallEvidenceNotRetained", "param($c) New-QuietRecallReference $c terminal 0 1", capture);

                string exported = Path.Combine(directory, "exported");
                DeliveryCmdletCases.Expect(runspace, "CompressRequiresZip", "param($c, $p) Export-QuietRecall $c $p -Compress 1", capture, exported);
                Require(DeliveryCmdletCases.Script(runspace, "param($c, $p) Export-QuietRecall $c $p", capture, exported).Count == 0, "An export without PassThru wrote output");
                var transport = (RecallTransportResult)DeliveryCmdletCases.Script(runspace, "param($c, $p) Export-QuietRecall $c $p -Zip -Compress 9 -PassThru", capture, exported + ".zip").Single().BaseObject;
                Require(transport.CompressionLevel == 9 && File.Exists(exported + ".zip"), "The ZIP export lost its level");
                var imported = (RecallCapture)DeliveryCmdletCases.Script(runspace, "param($p) Import-QuietRecall $p", exported).Single().BaseObject;
                Require(imported.RetainedBytes == 14, "The imported directory lost bytes");
                var unzipped = (RecallCapture)DeliveryCmdletCases.Script(runspace, "param($p, $r) Import-QuietRecall $p ([pscustomobject]'14') $r", exported + ".zip", Path.Combine(directory, "imports")).Single().BaseObject;
                Require(unzipped.RetainedBytes == 14, "The imported archive lost bytes");
                DeliveryCmdletCases.Expect(runspace, "RecallImportBudget", "param($p) Import-QuietRecall $p 13", exported);

                string root = Path.Combine(directory, "saved");
                DeliveryCmdletCases.Expect(runspace, "CompressRequiresZip", "param($c, $r) Save-QuietRecall $c -RecallRoot $r -Compress 1", capture, root);
                var saved = (RecallCapture)DeliveryCmdletCases.Script(runspace, "param($c, $r) Save-QuietRecall $c -RecallRoot $r -Zip", capture, root).Single().BaseObject;
                Require(saved.RecallName == "named" && File.Exists(saved.StoragePath + ".zip"), "The save lost its name or archive");
                var renamed = (RecallCapture)DeliveryCmdletCases.Script(runspace, "param($c, $r) Save-QuietRecall $c 'other' $r", Capture("x"), root).Single().BaseObject;
                Require(renamed.RecallName == "other", "An explicit name was ignored");
                string Listed(string arguments) => string.Join(",", DeliveryCmdletCases.Script(runspace, "param($r) Get-QuietSavedRecall -RecallRoot $r " + arguments, root)
                    .Select(item => ((RecallSavedInfo)item.BaseObject).RecallName).Order(StringComparer.Ordinal));
                Require(Listed("") == "named,other", "Listing: " + Listed(""));
                Require(Listed("-RecallName 'NAM*'") == "named", "Name filter: " + Listed("-RecallName 'NAM*'"));
                Require(Listed("-RecallId " + saved.RecallId.ToUpperInvariant()) == "named", "Identity filter: " + Listed("-RecallId " + saved.RecallId.ToUpperInvariant()));
                Require(DeliveryCmdletCases.Script(runspace, "param($r) Get-QuietSavedRecall -RecallRoot $r -MaxItems 1", root).Count == 1, "MaxItems was ignored");
                // Each cmdlet reports a failure as its own terminating error, never as an escaped exception.
                DeliveryCmdletCases.ExpectReported(runspace, typeof(GetQuietRecallCommand), "Get-QuietRecall 'text'");
                DeliveryCmdletCases.ExpectReported(runspace, typeof(NewQuietRecallReferenceCommand), "param($c) New-QuietRecallReference $c terminal 0 1", capture);
                DeliveryCmdletCases.ExpectReported(runspace, typeof(ExportQuietRecallCommand), "param($c, $p) Export-QuietRecall $c $p -Compress 1", capture, exported);
                DeliveryCmdletCases.ExpectReported(runspace, typeof(ImportQuietRecallCommand), "param($p) Import-QuietRecall $p 13", exported);
                DeliveryCmdletCases.ExpectReported(runspace, typeof(SaveQuietRecallCommand), "param($c, $r) Save-QuietRecall $c -RecallRoot $r -Compress 1", capture, root);
                DeliveryCmdletCases.ExpectReported(runspace, typeof(GetQuietSavedRecallCommand), "param($r) Get-QuietSavedRecall 'not-an-identity' -RecallRoot $r", root);
                return Task.CompletedTask;
            });
        }
        finally { try { Directory.Delete(directory, true); } catch (IOException) { } }
    }

    /// <summary>Five events over two streams, 14 observed bytes, all retained.</summary>
    /// <param name="name">Optional recall name.</param>
    private static RecallCapture Capture(string? name = null) => new(Guid.NewGuid().ToString("N"),
        [Event(1, "stdout", 0, 0, "aaaa"), Event(2, "stderr", 0, 4, "bb"), Event(3, "stdout", 4, 6, "cccc"), Event(4, "stderr", 2, 10, "dd"), Event(5, "stdout", 8, 12, "ee")],
        14, true, new RecallAnalysisSettings("Bytes", "Bytes", null, 1024), recallName: name);

    /// <summary>One retained event with ASCII bytes.</summary>
    private static RecallEvent Event(long sequence, string stream, long offset, long observed, string text) => new(sequence, stream, offset, observed, Encoding.ASCII.GetBytes(text));

    /// <summary>Renders a selection as sequence:stream:offset:text items and its completeness.</summary>
    private static string Render(RecallSelection selection) =>
        string.Join(",", selection.Select(item => $"{item.Sequence}:{item.Stream}:{item.Offset}:{Encoding.ASCII.GetString(item.Bytes)}")) + ";" + selection.SelectionComplete;

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }
}
