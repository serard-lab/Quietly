using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Quietly.Cmdlets;

/// <summary>Executable resolution, factories and frozen result properties of the invocation cmdlet, called directly.</summary>
internal static class InvocationUnitCases
{
    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("executable resolution searches PATH and PATHEXT, honours explicit directories and refuses what it cannot find", () =>
        {
            string directory = Path.Combine(Path.GetTempPath(), "quiet-resolve-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            string? path = Environment.GetEnvironmentVariable("PATH"), extensions = Environment.GetEnvironmentVariable("PATHEXT");
            try
            {
                string Missing(string name)
                {
                    try { return ApplicationResolver.Resolve(name, directory); }
                    catch (CommandNotFoundException) { return ""; }
                }
                string runner = Environment.ProcessPath!;
                Require(ApplicationResolver.Resolve(runner, directory) == runner, "An absolute executable was not kept");
                Require(Missing("") == "" && Missing(Path.GetPathRoot(directory)!) == "" && Missing("no-such-tool-" + Guid.NewGuid().ToString("N")) == "", "A missing executable was found");
                File.WriteAllText(Path.Combine(directory, "notes.txt"), "");
                Require(Missing(Path.Combine(directory, "notes.txt")) == "" || !OperatingSystem.IsWindows(), "A file outside PATHEXT was run on Windows");
                if (OperatingSystem.IsWindows())
                {
                    Require(Missing(Path.GetFileName(directory) + "\\none") == "" && Missing("C:none") == "", "A Windows relative form was found");
                    Environment.SetEnvironmentVariable("PATHEXT", null);
                    Require(ApplicationResolver.Resolve("cmd", directory).EndsWith("cmd.exe", StringComparison.OrdinalIgnoreCase), "The default PATHEXT did not find cmd.exe");
                }
                Environment.SetEnvironmentVariable("PATH", null);
                Require(Missing(Path.GetFileName(runner)) == "", "An executable was found without PATH");
            }
            finally
            {
                Environment.SetEnvironmentVariable("PATH", path);
                Environment.SetEnvironmentVariable("PATHEXT", extensions);
                Directory.Delete(directory, true);
            }
            return Task.CompletedTask;
        });

        await run("factories give each call fresh Data and State and refuse a non-block, several values or a non-table State", () =>
        {
            Runspace? previous = Runspace.DefaultRunspace;
            InitialSessionState state = InitialSessionState.Create();
            state.LanguageMode = PSLanguageMode.FullLanguage;
            using Runspace runspace = RunspaceFactory.CreateRunspace(state);
            runspace.Open();
            Runspace.DefaultRunspace = runspace;
            try
            {
                Hashtable Apply(Hashtable request) => InvokeQuietCallCommand.ApplyFactories(request);
                Hashtable applied = Apply(new Hashtable { ["DataFactory"] = ScriptBlock.Create("[pscustomobject]@{ A = 1 }"), ["StateFactory"] = ScriptBlock.Create("@{ B = 2 }") });
                Require(applied["Data"] is PSObject && applied["State"] is Hashtable && !applied.ContainsKey("DataFactory"), "Factories were not applied");
                Require(Apply(new Hashtable { ["DataFactory"] = ScriptBlock.Create("$null") }).ContainsKey("Data") && Apply(new Hashtable { ["DataFactory"] = ScriptBlock.Create("$null") })["Data"] is null, "A null factory value was lost");
                Require(Equals(Apply(new Hashtable { ["DataFactory"] = PSObject.AsPSObject(ScriptBlock.Create("5")) })["Data"], 5), "A wrapped factory was refused");
                foreach (var (request, code) in new (Hashtable, string)[]
                {
                    (new Hashtable { ["DataFactory"] = "text" }, "CallbackMustBeScriptBlock"),
                    (new Hashtable { ["DataFactory"] = ScriptBlock.Create("1; 2") }, "QuietFactoryMustReturnOneValue: DataFactory"),
                    (new Hashtable { ["StateFactory"] = ScriptBlock.Create("$null") }, "QuietStateFactoryMustReturnHashtable"),
                    (new Hashtable { ["StateFactory"] = ScriptBlock.Create("'text'") }, "QuietStateFactoryMustReturnHashtable"),
                })
                {
                    string observed = "";
                    try { Apply(request); } catch (InvalidOperationException error) { observed = error.Message; }
                    Require(observed == code, "Expected " + code + ", observed '" + observed + "'");
                }
            }
            finally { Runspace.DefaultRunspace = previous; }
            return Task.CompletedTask;
        });

        await run("invocation policy refuses a null mode, mixed formats and a Watch UI with a format, and native arguments keep scalars", () =>
        {
            string Refused(Hashtable request, bool prompt = false, bool console = false)
            {
                try { InvocationPolicy.Resolve(request, prompt, console); return ""; }
                catch (InvalidOperationException error) { return error.Message; }
            }
            Require(Refused(new Hashtable { ["Mode"] = null }) == "InvalidQuietMode", "A null mode was accepted");
            Require(Refused(new Hashtable { ["AsObject"] = true, ["AsYaml"] = true }) == "OutputFormatsAreExclusive"
                && Refused(new Hashtable { ["AsJson"] = true, ["AsYaml"] = true }) == "OutputFormatsAreExclusive"
                && Refused(new Hashtable { ["AsObject"] = true, ["AsJson"] = true }) == "OutputFormatsAreExclusive", "Mixed formats were accepted");
            Require(Refused(new Hashtable { ["Watch"] = 1, ["AsJson"] = true, ["UI"] = true }) == "WatchUiAndOutputFormatAreExclusive", "A Watch UI with a format was accepted");
            var formatted = InvocationPolicy.Resolve(new Hashtable { ["Watch"] = 1, ["AsJson"] = true, ["UI"] = false }, true, true);
            Require(formatted.UiMaxLines is null && formatted.Delivery == InvocationDelivery.Json, "A formatted Watch kept its UI");
            Require(InvocationPolicy.Resolve(new Hashtable { ["Watch"] = 1, ["Mode"] = "Script" }, false, true).UiMaxLines is null, "An explicit script mode watched with a UI");
            Require(InvocationPolicy.Resolve(new Hashtable { ["Watch"] = 1 }, false, true).UiMaxLines == 1, "A console Watch had no UI");
            Require(NativeCommandLine.Arguments("one").SequenceEqual(["one"]) && NativeCommandLine.Arguments(42).SequenceEqual(["42"]) && NativeCommandLine.Arguments(null).Length == 0, "A scalar argument changed");
            return Task.CompletedTask;
        });

        await run("frozen result properties read nothing from an unknown result or an unset name", () =>
        {
            var unknown = new PSObject();
            Require(FinalProperties.GetExecution(unknown) is null && FinalProperties.GetCompleteness(unknown) is null && FinalProperties.GetRecall(unknown) is null, "An unknown result had values");
            var known = new PSObject();
            FinalProperties.Set(known, "Execution", "frozen");
            Require(Equals(FinalProperties.GetExecution(known), "frozen") && FinalProperties.GetRecall(known) is null, "A set name was lost or an unset one appeared");
            return Task.CompletedTask;
        });
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
