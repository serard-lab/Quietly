using System.Management.Automation;
using System.Management.Automation.Runspaces;
using Quietly;

/// <summary>Fluent result methods, handler registry cmdlets and agent instruction cmdlets on the shared runspace.</summary>
internal static class ResultHandlerCases
{
    /// <summary>Runs the cases; telemetry must already be disabled for the shared configuration snapshot.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="runspace">Runspace exposing the invocation, handler and agent cmdlets.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, Runspace runspace)
    {
        string binary = Path.GetFileNameWithoutExtension(Environment.ProcessPath)!;
        string path = Environment.ProcessPath!;
        string Definition(string extra) => "@{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'}" + extra + "}";

        await run("result methods classify by default, by rule, cache the decision and refuse bad predicates", () =>
        {
            DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-result' " + Definition(";Execute={param($rt) 42}"));
            try
            {
                object success = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-result'}", path).Single();
                (string Chain, string Expected)[] table =
                [
                    ("$r.OnSuccess({$global:quietBranch += 's'}).OnFailure({$global:quietBranch += 'f'})", "s"),
                    ("$r.Success({$global:quietBranch += 's'}).Succes({$global:quietBranch += 'S'}).Failure({$global:quietBranch += 'f'})", "sS"),
                    ("$r.AsFailureWhen({param($x) $x.Data -eq 42}).OnSuccess({$global:quietBranch += 's'}).OnFailure({$global:quietBranch += 'f'})", "f"),
                    ("$r.AsFailureWhen({param($x) $false}).OnSuccess({$global:quietBranch += 's'})", "s"),
                    ("$r.AsFailureWhen({param($x) $false}).AsSuccessWhen({param($x) $false}).OnFailure({$global:quietBranch += 'f'})", "f"),
                    ("$r.AsSuccessWhen({param($x) $true}).OnSuccess({param($x) $global:quietBranch += [string]$x.Data})", "42"),
                ];
                foreach (var (chain, expected) in table)
                {
                    // Each row starts from a fresh result so that earlier rules never leak.
                    object result = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-result'}", path).Single();
                    string actual = string.Concat(DeliveryCmdletCases.Script(runspace, "param($r) $global:quietBranch = ''; $null = " + chain + "; $global:quietBranch", result).Select(item => item.ToString()));
                    Require(actual == expected, chain + ": " + actual);
                }
                string cached = string.Concat(DeliveryCmdletCases.Script(runspace,
                    "param($r) $global:quietCalls = 0; $global:quietBranch = ''; $null = $r.AsSuccessWhen({param($x) $global:quietCalls++; $true}).OnSuccess({}).OnSuccess({}); $null = $r.AsSuccessWhen({param($x) $global:quietCalls++; $false}).OnFailure({}); $global:quietCalls", success).Select(item => item.ToString()));
                Require(cached == "2", "The decision was not cached until a rule changed: " + cached);
                DeliveryCmdletCases.Expect(runspace, "QuietResultPredicateMustReturnBoolean: AsSuccessWhen", "param($r) $r.AsSuccessWhen({param($x) 'yes'}).OnSuccess({})", success);
                DeliveryCmdletCases.Expect(runspace, "QuietResultPredicateMustReturnBoolean: AsFailureWhen", "param($r) $r.AsSuccessWhen({param($x) $true}).AsFailureWhen({param($x) $true; $true}).OnSuccess({})", success);
                // The predicate re-enters once only, so a missing guard lets the case end instead of recursing without bound.
                DeliveryCmdletCases.Expect(runspace, "QuietResultPredicateReentry", "param($r) $global:quietReentered = $false; $r.AsFailureWhen({param($x) if (-not $global:quietReentered) { $global:quietReentered = $true; $null = $x.OnSuccess({}) }; $false}).OnSuccess({})", success);
                DeliveryCmdletCases.Expect(runspace, "Value cannot be null", "param($r) $r.AsSuccessWhen($null)", success);
                DeliveryCmdletCases.Expect(runspace, "Value cannot be null", "param($r) $r.OnFailure($null)", success);
                // A successful, complete result that still carries an error, or no error list at all, is not a default success.
                foreach (string error in new[] { "@('kept')", "$null" })
                {
                    PSObject synthetic = DeliveryCmdletCases.Script(runspace, "[pscustomobject]@{Outcome='Success';Error=" + error + "}").Single();
                    Quietly.Cmdlets.FinalProperties.Set(synthetic, "Completeness", new System.Collections.Hashtable { ["Source"] = true, ["Analysis"] = true });
                    Quietly.Cmdlets.ResultMethods.Attach(synthetic);
                    Require(string.Concat(DeliveryCmdletCases.Script(runspace, "param($r) $global:quietBranch = ''; $null = $r.OnSuccess({$global:quietBranch += 's'}).OnFailure({$global:quietBranch += 'f'}); $global:quietBranch", synthetic).Select(item => item.ToString())) == "f",
                        "A result with error " + error + " was a default success");
                }
                object unsupported = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='absent'}", path).Single();
                Require(string.Concat(DeliveryCmdletCases.Script(runspace, "param($r) $global:quietBranch = ''; $null = $r.OnSuccess({$global:quietBranch += 's'}).OnFailure({$global:quietBranch += 'f'}); $global:quietBranch", unsupported).Select(item => item.ToString())) == "f",
                    "An unsupported result was classified as a success");
            }
            finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-result; $global:quietBranch = $null; $global:quietCalls = $null"); }
            return Task.CompletedTask;
        });

        await run("the handler registry lists, filters, resolves and refuses incomplete, duplicate, silent and ambiguous handlers", () =>
        {
            try
            {
                DeliveryCmdletCases.Expect(runspace, "MissingHandlerField: Execute or CallbackFactory", "Register-QuietHandler 'probe-none' " + Definition(""));
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-a' " + Definition(";Execute={param($rt) (Resolve-QuietHandler $rt).Id};Documentation='doc'"));
                DeliveryCmdletCases.Expect(runspace, "HandlerAlreadyRegistered: probe-a", "Register-QuietHandler 'probe-a' " + Definition(";Execute={}"));
                List<PSObject> listed = DeliveryCmdletCases.Script(runspace, "Get-QuietHandler");
                Require(listed.Any(view => Equals(view.Properties["Id"].Value, "probe-a") && Equals(view.Properties["Documentation"].Value, "doc")), "The handler was not listed");
                Require(DeliveryCmdletCases.Script(runspace, "Get-QuietHandler '" + binary + "'").Count == listed.Count(view => Equals(view.Properties["Binary"].Value, binary))
                    && DeliveryCmdletCases.Script(runspace, "Get-QuietHandler 'no-such-binary'").Count == 0, "The binary filter was ignored");
                object resolved = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true;HandlerId='probe-a'}", path).Single();
                Require(Equals(DeliveryCmdletCases.Member(resolved, "Data"), "probe-a"), "Resolve-QuietHandler did not return the serving handler");
                DeliveryCmdletCases.Expect(runspace, "", "Resolve-QuietHandler 'not a runtime'");
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-b' " + Definition(";Execute={param($rt) 'b'}"));
                Require(Outcome(runspace, path) == "Failed:AmbiguousHandler", "Two matching handlers were not ambiguous");
                DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-b; Unregister-QuietHandler probe-a");
                foreach (var (extra, expected) in new[] {
                    (";Match={param($request, $version) $false};Execute={param($rt) 'x'}", "Unsupported:HandlerNotFound"),
                    (";Match={param($request, $version) 'yes'};Execute={param($rt) 'x'}", "Failed:ShapePredicateMustReturnOneBoolean"),
                    (";Match={param($request, $version) $true};Execute={param($rt) 'matched'}", "Success:matched") })
                {
                    DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-match' " + Definition(extra));
                    try { Require(Outcome(runspace, path) == expected, extra + ": " + Outcome(runspace, path)); }
                    finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-match"); }
                }
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-silent' @{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $true};Execute={param($rt) 'x'}}");
                Require(Outcome(runspace, path) == "Unsupported:HandlerNotFound", "A handler without a probe was selected");
                DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler probe-silent");
                DeliveryCmdletCases.Expect(runspace, "MissingHandlerField: Binary", "Register-QuietHandler 'probe-none' @{VersionRange='*';TestVersion={}}");
                DeliveryCmdletCases.Expect(runspace, "HandlerCallbackMustBeScriptBlock", "Register-QuietHandler 'probe-none' " + Definition(";Execute='text'"));
                foreach (var (id, definition, expected) in new[] {
                    ("probe-old", "@{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $false};Probe={'1.0'};Execute={param($rt) 'x'}}", "Unsupported:HandlerNotFound"),
                    ("probe-mute", "@{Binary='" + binary + "';VersionRange='*';TestVersion={param($v) $true};Probe={};Execute={param($rt) 'x'}}", "Failed:VersionProbeMustReturnOneValue") })
                {
                    DeliveryCmdletCases.Script(runspace, "Register-QuietHandler '" + id + "' " + definition);
                    try { Require(Outcome(runspace, path) == expected, id + ": " + Outcome(runspace, path)); }
                    finally { DeliveryCmdletCases.Script(runspace, "Unregister-QuietHandler " + id); }
                }
                // Only an .exe suffix is dropped from the binary name; a script keeps its extension.
                DeliveryCmdletCases.Script(runspace, "Register-QuietHandler 'probe-script' @{Binary='" + binary + ".cmd';VersionRange='*';TestVersion={param($v) $true};Probe={'1.0'};Execute={param($rt) 'x'}}");
                string scripts = Path.Combine(Path.GetTempPath(), "quiet-handler-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(scripts);
                try
                {
                    string script = Path.Combine(scripts, binary + ".cmd");
                    File.WriteAllText(script, "");
                    var runtime = new PSObject();
                    runtime.Properties.Add(new PSNoteProperty("Request", new System.Collections.Hashtable { ["FilePath"] = script, ["Environment"] = new System.Collections.Hashtable() }));
                    runtime.Properties.Add(new PSNoteProperty("State", new System.Collections.Hashtable()));
                    Require(Equals(Quietly.Cmdlets.HandlerRegistry.Resolve(runtime)?["Id"], "probe-script"), "A script binary lost its extension");
                }
                finally { Directory.Delete(scripts, true); }
            }
            finally { DeliveryCmdletCases.Script(runspace, "foreach ($id in 'probe-a','probe-b','probe-match','probe-silent','probe-old','probe-mute','probe-script') { Unregister-QuietHandler $id }"); }
            return Task.CompletedTask;
        });

        await run("agent instructions are read and installed, and WhatIf leaves the project untouched", () =>
        {
            string text = (string)DeliveryCmdletCases.Script(runspace, "Get-QuietAgentInstruction").Single().BaseObject;
            Require(text.Length > 0 && text.Contains('#'), "The distributed instructions were empty");
            string project = Path.Combine(Path.GetTempPath(), "quiet-agent-cmdlet-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(project);
            try
            {
                static PSObject[] Entries(PSObject result, string name) => ((object[])result.Properties[name].Value).Select(PSObject.AsPSObject).ToArray();
                static bool All(PSObject result, string status) => Entries(result, "Files").Concat(Entries(result, "Documents")).All(entry => Equals(entry.Properties["Status"].Value, status));
                PSObject preview = DeliveryCmdletCases.Script(runspace, "param($p) Add-QuietAgentInstruction $p -Agents -Claude -WhatIf", project).Single();
                Require(Entries(preview, "Files").Length > 0 && All(preview, "Simulated") && Directory.GetFileSystemEntries(project).Length == 0, "WhatIf changed the project or was not reported as simulated");
                PSObject applied = DeliveryCmdletCases.Script(runspace, "param($p) Add-QuietAgentInstruction $p -Agents -Claude -Skill", project).Single();
                var files = Entries(applied, "Files");
                var documents = Entries(applied, "Documents").Select(item => (string)item.Properties["Path"].Value).ToArray();
                Require(files.Length > 0 && files.All(entry => File.Exists((string)entry.Properties["Path"].Value) && entry.Properties["Document"].Value is string && entry.Properties["SourcePath"].Value is string
                    && entry.Properties["ReferencePath"].Value is string { Length: > 0 }) && All(applied, "Created")
                    && documents.Length > 0 && documents.All(File.Exists) && documents.All(path => path.StartsWith(Path.Combine(project, ".skills") + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)),
                    "The installation lost a file, a document, a reference, a status or the default document directory");
                Require(files.Any(entry => Path.GetFileName((string)entry.Properties["Path"].Value) == "AGENTS.md" && Equals(entry.Properties["Document"].Value, "Agents")), "The default document choice did not give AGENTS.md its Agents document");
                Require(DeliveryCmdletCases.Script(runspace, "param($p) & { $WhatIfPreference = $true; Add-QuietAgentInstruction $p -Agents }", project).Count == 1, "The WhatIf preference was not honoured");
                string current = Path.Combine(project, "current");
                Directory.CreateDirectory(current);
                PSObject located = DeliveryCmdletCases.Script(runspace, "param($p) $paths = $ExecutionContext.SessionState.Path; $saved = $paths.CurrentLocation.Path; $null = $paths.SetLocation($p); try { Add-QuietAgentInstruction -Agents -WhatIf } finally { $null = $paths.SetLocation($saved) }", current).Single();
                Require(Entries(located, "Files").Length > 0 && All(located, "Simulated") && Directory.GetFileSystemEntries(current).Length == 0, "A default location preview changed the project");
                PSObject preferred = DeliveryCmdletCases.Script(runspace, "param($p) & { $WhatIfPreference = $true; Add-QuietAgentInstruction $p -Agents }", current).Single();
                Require(All(preferred, "Simulated") && Directory.GetFileSystemEntries(current).Length == 0, "The WhatIf preference was not reported as simulated");
                PSObject forced = DeliveryCmdletCases.Script(runspace, "param($p) & { $WhatIfPreference = $true; Add-QuietAgentInstruction $p -Agents -WhatIf:$false }", current).Single();
                Require(All(forced, "Created") && Directory.GetFileSystemEntries(current).Length > 0, "An explicit WhatIf:$false did not override the preference");
                var root = typeof(QuietSession).GetProperty(nameof(QuietSession.Root))!;
                string savedRoot = QuietSession.Root;
                try
                {
                    root.SetValue(null, Path.Combine(project, "missing-module"));
                    DeliveryCmdletCases.ExpectReported(runspace, typeof(Quietly.Cmdlets.GetQuietAgentInstructionCommand), "Get-QuietAgentInstruction");
                }
                finally { root.SetValue(null, savedRoot); }
            }
            finally { try { Directory.Delete(project, true); } catch (IOException) { } }
            return Task.CompletedTask;
        });
    }

    /// <summary>Calls the runner binary without a handler identity and renders Outcome:Data, or Outcome:first error code.</summary>
    private static string Outcome(Runspace runspace, string path)
    {
        PSObject result = DeliveryCmdletCases.Script(runspace, "param($path) Invoke-QuietCall @{FilePath=$path;Environment=@{};AsObject=$true}", path).Single();
        string outcome = Convert.ToString(DeliveryCmdletCases.Member(result, "Outcome"))!;
        if (outcome == "Success") return outcome + ":" + DeliveryCmdletCases.Member(result, "Data");
        var errors = (object[])DeliveryCmdletCases.Member(result, "Error")!;
        string code = errors.Length == 0 ? "" : Convert.ToString(((System.Collections.IDictionary)PSObject.AsPSObject(errors[0]).BaseObject)["Code"])!;
        string message = errors.Length == 0 ? "" : Convert.ToString(((System.Collections.IDictionary)PSObject.AsPSObject(errors[0]).BaseObject)["Message"])!;
        return outcome + ":" + (code == "InvocationFailed" ? message : code);
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
