using System.Collections;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Text;
using Quietly;
using Quietly.Cmdlets;

/// <summary>Property, fuzz and contract cases for the compiled configuration cmdlets, driven through a real PowerShell runspace.</summary>
internal static class ConfigurationCmdletCases
{
    /// <summary>Fixed seed retained so any failing generated file can be replayed deterministically.</summary>
    private const int Seed = 20261109;

    /// <summary>Runs every configuration cmdlet case.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    /// <param name="root">Module root containing the pinned resources.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run, string root)
    {
        string work = Path.Combine(Path.GetTempPath(), "quiet-config-cmdlet-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(work);
        QuietSession.Initialize(root);
        using Runspace runspace = RunspaceFactory.CreateRunspace(Session());
        runspace.Open();

        await run("configuration cmdlet reports defaults for a missing file without creating anything", () =>
        {
            Reset();
            string path = Path.Combine(work, "missing", "config.yaml");
            var result = Invoke(runspace, "Test-QuietlyConfiguration", ("Path", path)).Single();
            var snapshot = (ConfigurationSnapshot)result.BaseObject;
            Require(snapshot.IsValid && !snapshot.Exists && snapshot.Errors.Length == 0, "Missing file was not a valid default configuration");
            Require(snapshot.Values.Count == 19 && snapshot.Origins.Values.Cast<string>().All(origin => origin == "Default"), "Defaults or origins changed");
            Require(!Directory.Exists(Path.GetDirectoryName(path)), "Validation created a directory");
            return Task.CompletedTask;
        });

        await run("configuration cmdlet marks YAML origins and resolves relative paths against the file", () =>
        {
            Reset();
            string path = Write(work, "origins", "schemaVersion: 1\ndelivery:\n  maxItems: 7\ntelemetry:\n  database: local.sqlite\n  enabled: false\n");
            var snapshot = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", path)).Single().BaseObject;
            Require(snapshot.IsValid, "Valid file rejected");
            Require((int)snapshot.Values["delivery.maxItems"]! == 7 && (bool)snapshot.Values["telemetry.enabled"]! == false, "Override lost");
            Require((string)snapshot.Values["telemetry.database"]! == Path.Combine(Path.GetDirectoryName(path)!, "local.sqlite"), "Relative path not resolved against the file");
            Require((string)snapshot.Origins["delivery.maxItems"]! == "Yaml" && (string)snapshot.Origins["gain.maxEvents"]! == "Default", "Origins wrong");
            Require((int)((PSObject)snapshot.Configuration.Properties["delivery"].Value).Properties["maxItems"].Value == 7, "Sectioned view lost the override");
            return Task.CompletedTask;
        });

        await run("configuration cmdlet reports stable codes with source locations", () =>
        {
            // Oracle written literally: (file body, expected code, key, line, column).
            (string Body, string Code, string Key, int Line, int Column)[] cases =
            [
                ("schemaVersion: 99\n", "UnsupportedConfigurationVersion", "schemaVersion", 1, 1),
                ("delivery:\n  maxItems: 3\n", "UnsupportedConfigurationVersion", "schemaVersion", 0, 0),
                ("schemaVersion: 1\nbogus:\n  a: 1\n", "UnknownOrInvalidConfigurationSection", "bogus", 2, 1),
                ("schemaVersion: 1\ndelivery:\n  nope: 1\n", "UnknownConfigurationKey", "delivery.nope", 3, 3),
            ("schemaVersion: 1\nstreams:\n  stdoutMode: Bytes\n", "UnknownConfigurationKey", "streams.stdoutMode", 3, 3),
            ("schemaVersion: 1\nstreams:\n  stderrMode: Text\n", "UnknownConfigurationKey", "streams.stderrMode", 3, 3),
                ("schemaVersion: 1\ndelivery:\n  maxItems: -1\n", "InvalidConfigurationNumber", "delivery.maxItems", 3, 3),
                ("schemaVersion: 1\ndelivery:\n  maxItems: 1.5\n", "InvalidConfigurationInteger", "delivery.maxItems", 3, 3),
                ("schemaVersion: 1\nengine:\n  hosting: Bad\n", "InvalidConfigurationEnum", "engine.hosting", 3, 3),
                ("schemaVersion: 1\ntelemetry:\n  enabled: maybe\n", "InvalidConfigurationBoolean", "telemetry.enabled", 3, 3),
                ("schemaVersion: &a 1\n", "YamlTagsAndAnchorsForbidden", "", 1, 16),
                ("schemaVersion: !!int 1\n", "YamlTagsAndAnchorsForbidden", "", 1, 16),
                ("schemaVersion: 1\ndelivery: *missing\n", "YamlAliasesForbidden", "", 2, 11),
                ("schemaVersion: 1\nschemaVersion: 1\n", "DuplicateOrInvalidConfigurationKey", "schemaVersion", 2, 1),
                ("schemaVersion: 1\n\"\": 1\n", "DuplicateOrInvalidConfigurationKey", "", 2, 1),
                ("schemaVersion: 1\n<<: 1\n", "DuplicateOrInvalidConfigurationKey", "<<", 2, 1),
                ("schemaVersion: 1\na:\n b:\n  c:\n   d:\n    e:\n     f:\n      g:\n       h:\n        i:\n         j: 1\n", "ConfigurationDepthLimit", "a.b.c.d.e.f.g.h.i", 11, 10),
                ("schemaVersion: [1]\n", "UnexpectedYamlStructure", "", 1, 16),
                ("schemaVersion: 'x\n", "InvalidYaml", "", 1, 16),
                (string.Concat(Enumerable.Range(0, 130).Select(index => $"k{index}: 1\n")), "ConfigurationStructureLimit", "", 127, 7),
            ];
            foreach (var (body, code, key, line, column) in cases) {
                Reset();
                var snapshot = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", Write(work, "codes", body))).Single().BaseObject;
                var error = snapshot.Errors.FirstOrDefault();
                // An unknown section is reported once, not once more per child.
                Require(code != "UnknownOrInvalidConfigurationSection" || snapshot.Errors.Length == 1, "An unknown section was reported " + snapshot.Errors.Length + " times");
                Require(!snapshot.IsValid && error != null && error.Code == code && error.Key == key && error.Line == line && error.Column == column,
                    $"Expected {code} {key} {line}:{column} but got {(error == null ? "none" : $"{error.Code} {error.Key} {error.Line}:{error.Column}")} for: {body.Replace("\n", "\\n")}");
            }
            string directory = Path.Combine(work, "a-directory.yaml"); Directory.CreateDirectory(directory);
            var folder = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", directory)).Single().BaseObject;
            Require(folder.Errors.Single() is { Code: "ConfigurationPathIsDirectory", Key: "", Line: 0, Column: 0 }, "Directory path code changed: " + folder.Errors.Single());
            return Task.CompletedTask;
        });

        await run("configuration validation verifies the YAML library before it loads it", async () =>
        {
            string staged = Path.Combine(work, "unverified");
            Directory.CreateDirectory(Path.Combine(staged, "resources"));
            File.Copy(Path.Combine(root, "resources", "dependencies.lock.json"), Path.Combine(staged, "resources", "dependencies.lock.json"));
            ConfigurationSnapshot snapshot = await ConfigurationService.ValidateAsync(Write(work, "verified", "schemaVersion: 1\n"), staged);
            Require(snapshot.Errors.Single() is { Code: "DependencyIntegrityFailed: resources/yaml/YamlDotNet.dll", Key: "", Line: 0, Column: 0 }, "The missing library was not refused by its hash check: " + snapshot.Errors.Single());
        });

        await run("a snapshot of the default file never replaces a configuration imported meanwhile", () =>
        {
            Reset();
            var imported = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", Write(work, "imported", "schemaVersion: 1\n"))).Single().BaseObject;
            var fromDefault = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", Write(work, "default", "schemaVersion: 1\n"))).Single().BaseObject;
            try
            {
                QuietSession.Configuration = imported;
                Require(ReferenceEquals(ConfigurationService.Adopt(fromDefault), imported) && ReferenceEquals(QuietSession.Configuration, imported), "The default file replaced an imported configuration");
                Reset();
                Require(ReferenceEquals(ConfigurationService.Adopt(fromDefault), fromDefault) && ReferenceEquals(QuietSession.Configuration, fromDefault), "The default file was not adopted by an empty session");
            }
            finally { Reset(); }
            return Task.CompletedTask;
        });

        await run("generated numeric settings are accepted exactly when inside their range", () =>
        {
            // Oracle table written literally on purpose.
            (string Section, string Name, double Min, double Max)[] ranges =
            [
                ("delivery", "maxItems", 0, 1000), ("delivery", "maxTrackedRepresentations", 1, 65536), ("gain", "maxEvents", 1, 1000000),
                ("streams", "readBlockBytes", 1024, 16384), ("streams", "maxRecordBytes", 1, 100000),
            ];
            var random = new Random(Seed);
            for (int iteration = 0; iteration < 400; iteration++) {
                var (section, name, min, max) = ranges[random.Next(ranges.Length)];
                long candidate = (long)Math.Floor(min - 3 + random.NextDouble() * (max - min + 6));
                bool inside = candidate >= min && candidate <= max;
                Reset();
                var snapshot = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", Write(work, "numeric", $"schemaVersion: 1\n{section}:\n  {name}: {candidate}\n"))).Single().BaseObject;
                Require(snapshot.IsValid == inside, $"{section}.{name}={candidate} validity should be {inside}");
                if (!inside) Require(snapshot.Errors.Single().Code == "InvalidConfigurationNumber", "Out-of-range code changed");
            }
            return Task.CompletedTask;
        });

        await run("malformed and random configuration files never escape as exceptions", () =>
        {
            var random = new Random(Seed + 1);
            string alphabet = "schemaVersion:delivery maxItems\n\t -~#&*!{}[]|>'\",.%@`0123456789é";
            for (int iteration = 0; iteration < 300; iteration++) {
                var text = new StringBuilder(random.Next(0, 200));
                for (int index = 0, length = random.Next(0, 200); index < length; index++) text.Append(alphabet[random.Next(alphabet.Length)]);
                Reset();
                string path = Path.Combine(work, "fuzz.yaml");
                File.WriteAllText(path, text.ToString(), new UTF8Encoding(false));
                var snapshot = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", path)).Single().BaseObject;
                Require(snapshot.IsValid || snapshot.Errors.All(error => error.Code.Length > 0), "Invalid result without a stable code");
            }
            File.WriteAllBytes(Path.Combine(work, "binary.yaml"), [0xFF, 0xFE, 0x00, 0x80, 0xC3, 0x28]);
            Reset();
            Require(!((ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", Path.Combine(work, "binary.yaml"))).Single().BaseObject).IsValid, "Invalid UTF-8 accepted");
            File.WriteAllText(Path.Combine(work, "large.yaml"), "schemaVersion: 1\n# " + new string('x', 70000), new UTF8Encoding(false));
            Reset();
            Require(((ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", Path.Combine(work, "large.yaml"))).Single().BaseObject).Errors.Single().Code == "ConfigurationSizeLimit", "Size limit lost");
            return Task.CompletedTask;
        });

        await run("New-QuietlyConfiguration never overwrites without Force and honors WhatIf", () =>
        {
            Reset();
            string path = Path.Combine(work, "new", "config.yaml");
            Invoke(runspace, "New-QuietlyConfiguration", ("Path", path), ("WhatIf", true));
            Require(!File.Exists(path), "WhatIf wrote the file");
            var created = Invoke(runspace, "New-QuietlyConfiguration", ("Path", path)).Single();
            Require(created.BaseObject is FileInfo info && info.FullName == path && File.ReadAllText(path) == ConfigurationSchema.RenderTemplate(), "Template not written");
            Require(!File.ReadAllText(path).Contains('\r') && File.ReadAllBytes(path)[0] != 0xEF, "Template is not LF without BOM");
            ExpectFailure(runspace, "ConfigurationFileExists", "New-QuietlyConfiguration", ("Path", path));
            File.WriteAllText(path, "changed");
            Invoke(runspace, "New-QuietlyConfiguration", ("Path", path), ("Force", true));
            Require(File.ReadAllText(path) == ConfigurationSchema.RenderTemplate(), "Force did not replace the file");
            var round = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration", ("Path", path)).Single().BaseObject;
            Require(round.IsValid && round.Origins.Values.Cast<string>().All(origin => origin == "Yaml"), "Generated template is not a valid full configuration");
            return Task.CompletedTask;
        });

        await run("New-QuietlyConfiguration announces its write and its template writer creates new or replaces only on request", async () =>
        {
            Reset();
            string announced = Path.Combine(work, "announced-" + Guid.NewGuid().ToString("N")[..8], "config.yaml");
            using (var shell = PowerShell.Create(runspace))
            {
                shell.AddCommand("New-QuietlyConfiguration").AddParameter("Path", announced).AddParameter("Verbose");
                shell.Invoke();
                Require(File.Exists(announced) && shell.Streams.Verbose.Any(record => record.Message.Contains("Write Quietly configuration", StringComparison.Ordinal) && record.Message.Contains(announced, StringComparison.Ordinal)), "The write was not announced with its action and target");
            }
            string existing = Path.Combine(Path.GetDirectoryName(announced)!, "existing.yaml");
            File.WriteAllText(existing, "a longer original body");
            bool refused = false;
            try { await NewQuietlyConfigurationCommand.WriteTemplateAsync(existing, "new", false); } catch (IOException) { refused = true; }
            Require(refused && File.ReadAllText(existing) == "a longer original body", "The template writer replaced a file without a request");
            await NewQuietlyConfigurationCommand.WriteTemplateAsync(existing, "new", true);
            Require(File.ReadAllText(existing) == "new", "A requested replacement kept old bytes");
            return;
        });

        await run("Test-QuietlyConfiguration turns an unusable path into its stable error record", () =>
        {
            Reset();
            try { Invoke(runspace, "Test-QuietlyConfiguration", ("Path", "bad\0.yaml")); throw new InvalidOperationException("A path with a null character was validated"); }
            catch (Exception error) when (error is IContainsErrorRecord { ErrorRecord: var record } && record.Exception is InvalidOperationException && record.FullyQualifiedErrorId.EndsWith("," + typeof(TestQuietlyConfigurationCommand).FullName, StringComparison.Ordinal)) { }
            return Task.CompletedTask;
        });

        await run("Import-QuietlyConfiguration replaces the snapshot only when valid and refuses engine-changing reloads", () =>
        {
            Reset();
            string good = Write(work, "import", "schemaVersion: 1\ndelivery:\n  maxItems: 3\n");
            Invoke(runspace, "Import-QuietlyConfiguration", ("Path", good));
            Require(Setting(runspace, "delivery.maxItems") is 3, "Import did not publish the snapshot");
            File.WriteAllText(good, "schemaVersion: 1\ndelivery:\n  maxItems: 5\n");
            Require(Setting(runspace, "delivery.maxItems") is 3, "Snapshot reloaded implicitly");
            ExpectFailure(runspace, "InvalidQuietConfiguration", "Import-QuietlyConfiguration", ("Path", Write(work, "import-bad", "schemaVersion: 99\n")));
            Require(Setting(runspace, "delivery.maxItems") is 3, "Invalid import replaced the snapshot");
            Invoke(runspace, "Import-QuietlyConfiguration", ("Path", good));
            Require(Setting(runspace, "delivery.maxItems") is 5, "Explicit reload ignored");
            QuietSession.Engine = new EngineConnection { Mode = "InProcess", Database = (string)QuietSession.Configuration!.Values["telemetry.database"]! };
            try {
                Invoke(runspace, "Import-QuietlyConfiguration", ("Path", good));
                ExpectFailure(runspace, "ConfigurationEngineChangeRequiresStop-QuietEngine", "Import-QuietlyConfiguration", ("Path", Write(work, "import-db", "schemaVersion: 1\ntelemetry:\n  database: other.sqlite\n")));
                ExpectFailure(runspace, "ConfigurationEngineChangeRequiresStop-QuietEngine", "Import-QuietlyConfiguration", ("Path", Write(work, "import-host", "schemaVersion: 1\nengine:\n  hosting: Process\n")));
            } finally { QuietSession.Engine = null; }
            return Task.CompletedTask;
        });

        await run("configuration cmdlets without a path use the default file under the current location", () =>
        {
            Reset();
            string location = Path.Combine(work, "default-" + Guid.NewGuid().ToString("N")[..8]); Directory.CreateDirectory(location);
            string expected = Path.Combine(location, "settings", "config.yaml");
            string? before = Environment.GetEnvironmentVariable("QUIETLY_CONFIG_DIRECTORY");
            string previous = runspace.SessionStateProxy.Path.CurrentFileSystemLocation.ProviderPath;
            Environment.SetEnvironmentVariable("QUIETLY_CONFIG_DIRECTORY", "settings");
            try
            {
                runspace.SessionStateProxy.Path.SetLocation(WildcardPattern.Escape(location));
                var missing = (ConfigurationSnapshot)Invoke(runspace, "Test-QuietlyConfiguration").Single().BaseObject;
                Require(missing.Path == expected && !missing.Exists, "Test did not resolve the default path against the location");
                var created = Invoke(runspace, "New-QuietlyConfiguration").Single();
                Require(created.BaseObject is FileInfo info && info.FullName == expected && File.Exists(expected), "New did not write the default file");
                File.WriteAllText(expected, "schemaVersion: 1\ndelivery:\n  maxItems: 6\n");
                Invoke(runspace, "Import-QuietlyConfiguration");
                Require(Setting(runspace, "delivery.maxItems") is 6, "Import did not read the default file");
                Require(ReferenceEquals(Invoke(runspace, "Get-QuietConfigurationSnapshot").Single().BaseObject, QuietSession.Configuration), "The snapshot cmdlet did not return the live session snapshot");
                Reset();
                File.WriteAllText(expected, "schemaVersion: 99\n");
                foreach (string command in new[] { "Get-QuietlyConfiguration", "Get-QuietConfigurationSnapshot" }) ExpectFailure(runspace, "InvalidQuietConfiguration", command);
                ExpectFailure(runspace, "InvalidQuietConfiguration", "Get-QuietSetting", ("Name", "delivery.maxItems"));
            }
            finally
            {
                Environment.SetEnvironmentVariable("QUIETLY_CONFIG_DIRECTORY", before);
                runspace.SessionStateProxy.Path.SetLocation(WildcardPattern.Escape(previous));
                Reset();
            }
            return Task.CompletedTask;
        });

        await run("the default configuration file lives in the .quietly folder of the user profile without an override", () =>
        {
            string expected = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".quietly", "config.yaml");
            string? before = Environment.GetEnvironmentVariable("QUIETLY_CONFIG_DIRECTORY");
            try
            {
                foreach (string? unset in new[] { null, " " })
                {
                    Environment.SetEnvironmentVariable("QUIETLY_CONFIG_DIRECTORY", unset);
                    Require(ConfigurationService.DefaultPath(work) == expected, "The default file is not in the user profile: " + ConfigurationService.DefaultPath(work));
                }
            }
            finally { Environment.SetEnvironmentVariable("QUIETLY_CONFIG_DIRECTORY", before); }
            return Task.CompletedTask;
        });

        await run("Get-QuietlyConfiguration returns a detached view", () =>
        {
            Reset();
            string path = Write(work, "detached", "schemaVersion: 1\ndelivery:\n  maxItems: 4\n");
            var imported = Invoke(runspace, "Import-QuietlyConfiguration", ("Path", path)).Single();
            var first = Invoke(runspace, "Get-QuietlyConfiguration").Single();
            foreach (PSObject report in new[] { imported, first })
            {
                var origins = (PSObject)report.Properties["Origins"].Value;
                Require((string)report.Properties["Path"].Value == path && (string)origins.Properties["delivery.maxItems"].Value == "Yaml" && (string)origins.Properties["delivery.maxOutputBytes"].Value == "Default", "The report lost its path or origins");
            }
            ((PSObject)first.Properties["Configuration"].Value).Properties["delivery"].Value = null;
            var second = Invoke(runspace, "Get-QuietlyConfiguration").Single();
            var delivery = (PSObject)((PSObject)second.Properties["Configuration"].Value).Properties["delivery"].Value;
            Require((int)delivery.Properties["maxItems"].Value == 4, "Public view mutated the snapshot");
            return Task.CompletedTask;
        });

        await run("Assert-QuietResources passes an inventoried resource and fails an unknown one with its code", () =>
        {
            QuietSession.Initialize(root);
            Require(Invoke(runspace, "Assert-QuietResources", ("RelativePath", "resources/yaml/YamlDotNet.dll")).Count == 0, "A verified resource wrote output");
            ExpectFailure(runspace, "DependencyNotInventoried", "Assert-QuietResources", ("RelativePath", "resources/yaml/Missing.dll"));
            return Task.CompletedTask;
        });

        await run("resource verification memoizes successes, rejects unknown paths and detects tampering", async () =>
        {
            await ResourceVerifier.VerifyAsync(root, "resources/yaml/YamlDotNet.dll");
            await ResourceVerifier.VerifyAsync(root, "resources/yaml/YamlDotNet.dll");
            foreach (string unknown in new[] { "resources/yaml/Missing.dll", "../outside.dll" }) {
                try { await ResourceVerifier.VerifyAsync(root, unknown); throw new Exception("Unknown resource accepted: " + unknown); }
                catch (InvalidDataException error) when (error.Message == "DependencyNotInventoried") { }
            }
            // Tamper with a staged copy of the module resources, never the product tree.
            string staged = Path.Combine(work, "tamper");
            foreach (string name in new[] { "resources/dependencies.lock.json", "resources/yaml/YamlDotNet.dll" }) {
                Directory.CreateDirectory(Path.GetDirectoryName(Path.Combine(staged, name))!);
                File.Copy(Path.Combine(root, name), Path.Combine(staged, name));
            }
            await ResourceVerifier.VerifyAsync(staged, "resources/yaml/YamlDotNet.dll");
            using (var stream = new FileStream(Path.Combine(staged, "resources/yaml/YamlDotNet.dll"), FileMode.Open, FileAccess.Write)) { stream.Seek(100, SeekOrigin.Begin); stream.WriteByte(0x7F); }
            File.SetLastWriteTimeUtc(Path.Combine(staged, "resources/yaml/YamlDotNet.dll"), DateTime.UtcNow.AddMinutes(5));
            try { await ResourceVerifier.VerifyAsync(staged, "resources/yaml/YamlDotNet.dll"); throw new Exception("Tampered resource accepted"); }
            catch (InvalidDataException error) when (error.Message == "DependencyIntegrityFailed: resources/yaml/YamlDotNet.dll") { }
        });

        QuietSession.Initialize(root);
        try { Directory.Delete(work, true); } catch (IOException) { }
    }

    /// <summary>Builds a session that exposes only the configuration cmdlets under test.</summary>
    private static InitialSessionState Session()
    {
        var state = InitialSessionState.CreateDefault2();
        foreach (var (name, type) in new (string, Type)[] {
            ("Test-QuietlyConfiguration", typeof(TestQuietlyConfigurationCommand)), ("Import-QuietlyConfiguration", typeof(ImportQuietlyConfigurationCommand)),
            ("Get-QuietlyConfiguration", typeof(GetQuietlyConfigurationCommand)), ("New-QuietlyConfiguration", typeof(NewQuietlyConfigurationCommand)),
            ("Get-QuietSetting", typeof(GetQuietSettingCommand)), ("Get-QuietConfigurationSnapshot", typeof(GetQuietConfigurationSnapshotCommand)),
            ("Assert-QuietResources", typeof(AssertQuietResourcesCommand)) })
            state.Commands.Add(new SessionStateCmdletEntry(name, type, null));
        return state;
    }

    /// <summary>Forgets the session snapshot so each case starts from the file system.</summary>
    private static void Reset() => QuietSession.Configuration = null;

    /// <summary>Writes a configuration body to a fresh directory and returns its path.</summary>
    private static string Write(string work, string name, string body)
    {
        string directory = Path.Combine(work, name + "-" + Guid.NewGuid().ToString("N")[..8]); Directory.CreateDirectory(directory);
        string path = Path.Combine(directory, "config.yaml");
        File.WriteAllText(path, body, new UTF8Encoding(false));
        return path;
    }

    /// <summary>Reads a setting through the internal cmdlet.</summary>
    private static object? Setting(Runspace runspace, string name) => Invoke(runspace, "Get-QuietSetting", ("Name", name)).Single().BaseObject;

    /// <summary>Runs one cmdlet with named parameters and returns its output.</summary>
    private static List<PSObject> Invoke(Runspace runspace, string command, params (string Name, object Value)[] parameters)
    {
        using var shell = PowerShell.Create(runspace);
        shell.AddCommand(command);
        foreach (var (name, value) in parameters) { if (value is true) shell.AddParameter(name); else shell.AddParameter(name, value); }
        return shell.Invoke().ToList();
    }

    /// <summary>Requires a terminating error whose innermost message starts with the code.</summary>
    private static void ExpectFailure(Runspace runspace, string code, string command, params (string Name, object Value)[] parameters)
    {
        try { Invoke(runspace, command, parameters); }
        catch (Exception error) when (ConfigurationService.Innermost(error).Message.StartsWith(code, StringComparison.Ordinal))
        {
            // Fail raises the code as the error id of an InvalidOperationException; an escaped exception carries neither.
            var record = (error as IContainsErrorRecord)?.ErrorRecord;
            Require(record?.Exception is InvalidOperationException && record.FullyQualifiedErrorId.StartsWith(code.Split(':')[0] + ",", StringComparison.Ordinal), $"{command} let {code} escape without its stable error record");
            return;
        }
        throw new Exception($"{command} did not fail with {code}");
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
