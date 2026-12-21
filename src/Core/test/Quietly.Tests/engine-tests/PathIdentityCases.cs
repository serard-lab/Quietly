using System.Collections;
using Quietly;

/// <summary>Independent assertions for path keys and the probe cache identity built on them.</summary>
internal static class PathIdentityCases
{
    /// <summary>Registers the cases; each creates and removes its own file.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("path keys ignore case on Windows only", () =>
        {
            Require(PathKeys.For(true).Equals("C:/Tools/git.exe", "c:/tools/GIT.EXE"), "Windows path keys compared case");
            Require(!PathKeys.For(false).Equals("/usr/bin/git", "/usr/bin/GIT"), "Unix path keys ignored case");
            Require(ReferenceEquals(PathKeys.Comparer, PathKeys.For(OperatingSystem.IsWindows())), "The host comparer is not the host family's");
            return Task.CompletedTask;
        });
        await run("private terminal directories are new, empty and named by their prefix", () =>
        {
            string first = PrivateDirectory.Create("quietcli-case-"), second = PrivateDirectory.Create("quietcli-case-");
            try
            {
                foreach (string path in new[] { first, second })
                    Require(Path.GetDirectoryName(path) == Path.GetFullPath(Path.GetTempPath()).TrimEnd(Path.DirectorySeparatorChar) && Path.GetFileName(path).StartsWith("quietcli-case-", StringComparison.Ordinal) && Directory.Exists(path) && Directory.GetFileSystemEntries(path).Length == 0, "A private directory was not created empty under the temporary folder");
                Require(first != second, "Two private directories shared a path");
            }
            finally { Directory.Delete(first); Directory.Delete(second); }
            return Task.CompletedTask;
        });
        await run("probe identity is exact, ordered by path keys and independent of entry order", () =>
        {
            string file = Path.Combine(Path.GetTempPath(), "quietcli-probe-" + Guid.NewGuid().ToString("N") + ".exe");
            File.WriteAllBytes(file, [1, 2, 3]);
            try
            {
                var info = new FileInfo(file);
                string prefix = "4:tool" + Field(info.FullName) + "1:3" + Field(info.LastWriteTimeUtc.Ticks.ToString(System.Globalization.CultureInfo.InvariantCulture));
                Require(ProbeIdentity.Build("tool", file, new Hashtable()) == prefix, "Identity without overrides changed");
                bool lowerFirst = PathKeys.Comparer.Compare("a", "B") < 0;
                string expected = prefix + (lowerFirst ? "1:a1:x" + "1:B-1:" : "1:B-1:" + "1:a1:x");
                Require(ProbeIdentity.Build("tool", file, new Hashtable { ["B"] = null, ["a"] = "x" }) == expected, "Overrides were not ordered by path keys");
                Require(ProbeIdentity.Build("tool", file, new Hashtable { ["a"] = "x", ["B"] = null }) == expected, "Entry order changed the identity");
                Require(ProbeIdentity.Build("tool", file, new Hashtable { ["a"] = "" }) == prefix + "1:a0:", "An empty override was confused with a removal");
                foreach (var invalid in new Hashtable[] { new() { [1] = "x" }, new() { ["a"] = 1 } })
                {
                    try { _ = ProbeIdentity.Build("tool", file, invalid); throw new Exception("A non-string override was accepted"); }
                    catch (InvalidDataException error) when (error.Message == "InvalidEnvironment") { }
                }
            }
            finally { File.Delete(file); }
            try { _ = ProbeIdentity.Build("tool", file, new Hashtable()); throw new Exception("A missing executable was identified"); }
            catch (FileNotFoundException error) when (error.Message == "ProbeExecutableUnavailable" && error.FileName == file) { }
            return Task.CompletedTask;
        });
    }

    /// <summary>Writes one length-prefixed identity field, as the oracle of the format.</summary>
    /// <param name="value">Field value.</param>
    private static string Field(string value) => value.Length + ":" + value;

    /// <summary>Checks an independently known invariant.</summary>
    /// <param name="condition">Required condition.</param>
    /// <param name="message">Diagnostic on failure.</param>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
