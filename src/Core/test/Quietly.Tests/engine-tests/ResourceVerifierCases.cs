using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Quietly;

/// <summary>Resource inventory checks against synthetic module roots, never the product tree.</summary>
internal static class ResourceVerifierCases
{
    /// <summary>Native file built for the current platform.</summary>
    private static readonly string Current = $"resources/runtime/runtimes/{RuntimeInformation.RuntimeIdentifier}/native/a.bin";
    /// <summary>Native file of another platform, absent from disk.</summary>
    private const string Other = "resources/runtime/runtimes/zz-other/native/b.bin";
    /// <summary>Transport file of a third platform.</summary>
    private const string Transport = "resources/transport/zz-transport/t.bin";
    /// <summary>Managed resource without a platform, absent from disk.</summary>
    private const string Managed = "resources/yaml/y.dll";

    /// <summary>Registers the cases; each one forgets the process memo before and after itself.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        string work = Path.Combine(Path.GetTempPath(), "quiet-resource-verifier-" + Guid.NewGuid().ToString("N"));
        try
        {
            await run("resource verification checks the files of the platform, or all of them for an unknown one", async () =>
            {
                ResourceVerifier.Reset();
                string root = Root(work, "platforms", new() { [Current] = "current", [Transport] = "transport" },
                    [(Current, Digest("current")), (Other, Digest("other")), (Transport, Digest("transport")), (Managed, Digest("managed"))]);
                await ResourceVerifier.VerifyAsync(root);
                await ResourceVerifier.VerifyAsync(root, null, RuntimeInformation.RuntimeIdentifier);
                await ResourceVerifier.VerifyAsync(root, "", RuntimeInformation.RuntimeIdentifier);
                await ResourceVerifier.VerifyAsync(root, null, "zz-transport");
                await ResourceVerifier.VerifyAsync(root, Transport, "zz-unknown");
                await Fails("DependencyIntegrityFailed: " + Other, () => ResourceVerifier.VerifyAsync(root, null, "zz-unknown"));
                await Fails("DependencyIntegrityFailed: " + Other, () => ResourceVerifier.VerifyAsync(root, null, "zz-other"));
                await Fails("DependencyIntegrityFailed: " + Managed, () => ResourceVerifier.VerifyAsync(root, Managed, RuntimeInformation.RuntimeIdentifier));
                await Fails("DependencyNotInventoried", () => ResourceVerifier.VerifyAsync(root, "resources/nope.bin"));
                await Fails("DependencyManifestMissing", () => ResourceVerifier.VerifyAsync(Path.Combine(work, "absent")));
                ResourceVerifier.Reset();
            });

            await run("resource verification refuses unsafe paths and a wrong digest", async () =>
            {
                ResourceVerifier.Reset();
                string root = Root(work, "unsafe", new() { ["resources/good.bin"] = "good", ["resources/bad.bin"] = "bad" },
                    [("resources/../outside.bin", Digest("x")), ("other/x.bin", Digest("x")), ("resources/a b.bin", Digest("x")), ("resources/good.bin", Digest("good")), ("resources/bad.bin", Digest("good"))]);
                foreach (string path in new[] { "resources/../outside.bin", "other/x.bin", "resources/a b.bin" })
                    await Fails("DependencyUnsafePath", () => ResourceVerifier.VerifyAsync(root, path));
                await ResourceVerifier.VerifyAsync(root, "resources/good.bin");
                await Fails("DependencyIntegrityFailed: resources/bad.bin", () => ResourceVerifier.VerifyAsync(root, "resources/bad.bin"));
                ResourceVerifier.Reset();
            });

            await run("resource verification memoizes a file and a manifest by full path, and forgets both on reset", async () =>
            {
                ResourceVerifier.Reset();
                DateTime time = new(2026, 1, 2, 3, 4, 5, DateTimeKind.Utc);
                string first = Root(work, "first", new() { [Managed] = "aaaa" }, [(Managed, Digest("aaaa"))], time);
                // Same length and write times as the first root, but another content and the digest of that content.
                string second = Root(work, "second", new() { [Managed] = "bbbb" }, [(Managed, Digest("bbbb"))], time);
                string tampered = Root(work, "tampered", new() { [Managed] = "cccc" }, [(Managed, Digest("aaaa"))], time);
                await ResourceVerifier.VerifyAsync(first, Managed);
                await ResourceVerifier.VerifyAsync(second, Managed);
                await Fails("DependencyIntegrityFailed: " + Managed, () => ResourceVerifier.VerifyAsync(tampered, Managed));

                // In place, a change that keeps the length and the write time is trusted until the memo is reset.
                Write(first, Managed, "dddd", time);
                await ResourceVerifier.VerifyAsync(first, Managed);
                ResourceVerifier.Reset();
                await Fails("DependencyIntegrityFailed: " + Managed, () => ResourceVerifier.VerifyAsync(first, Managed));
                Write(first, "resources/dependencies.lock.json", Manifest([(Managed, Digest("dddd"))]), time);
                await Fails("DependencyIntegrityFailed: " + Managed, () => ResourceVerifier.VerifyAsync(first, Managed));
                ResourceVerifier.Reset();
                await ResourceVerifier.VerifyAsync(first, Managed);
                ResourceVerifier.Reset();
            });

            await run("a new module session verifies its resources again", async () =>
            {
                ResourceVerifier.Reset();
                string savedRoot = QuietSession.Root, savedName = QuietSession.ModuleName;
                DateTime time = new(2026, 1, 2, 3, 4, 5, DateTimeKind.Utc);
                string root = Root(work, "session", new() { [Managed] = "aaaa" }, [(Managed, Digest("aaaa"))], time);
                try
                {
                    await ResourceVerifier.VerifyAsync(root, Managed);
                    // Same length and write time: the memo of the session still trusts the changed file.
                    Write(root, Managed, "dddd", time);
                    await ResourceVerifier.VerifyAsync(root, Managed);
                    QuietSession.Initialize(root);
                    await Fails("DependencyIntegrityFailed: " + Managed, () => ResourceVerifier.VerifyAsync(root, Managed));
                }
                finally { QuietSession.Initialize(savedRoot, savedName); }
            });
        }
        finally
        {
            ResourceVerifier.Reset();
            try { Directory.Delete(work, true); } catch (IOException) { }
        }
    }

    /// <summary>Writes a module root with a manifest and some of its files.</summary>
    /// <param name="work">Parent directory of every root.</param>
    /// <param name="name">Root directory name.</param>
    /// <param name="files">Files written, by module-relative path.</param>
    /// <param name="entries">Manifest entries in order.</param>
    /// <param name="time">Optional write time given to every file.</param>
    private static string Root(string work, string name, Dictionary<string, string> files, (string Path, string Sha256)[] entries, DateTime? time = null)
    {
        string root = Path.Combine(work, name);
        Write(root, "resources/dependencies.lock.json", Manifest(entries), time);
        foreach (var (path, text) in files) Write(root, path, text, time);
        return root;
    }

    /// <summary>Writes one UTF-8 file and optionally fixes its write time.</summary>
    /// <param name="root">Module root.</param>
    /// <param name="path">Module-relative path.</param>
    /// <param name="text">Content.</param>
    /// <param name="time">Optional write time.</param>
    private static void Write(string root, string path, string text, DateTime? time)
    {
        string full = Path.Combine(root, path);
        Directory.CreateDirectory(Path.GetDirectoryName(full)!);
        File.WriteAllText(full, text, new UTF8Encoding(false));
        if (time is DateTime value) File.SetLastWriteTimeUtc(full, value);
    }

    /// <summary>Serializes an inventory with the shape of the product manifest.</summary>
    /// <param name="entries">Entries in order.</param>
    private static string Manifest((string Path, string Sha256)[] entries) =>
        JsonSerializer.Serialize(new { Files = entries.Select(entry => new Dictionary<string, string> { ["Path"] = entry.Path, ["SHA256"] = entry.Sha256 }).ToArray() });

    /// <summary>Upper-case SHA-256 of a UTF-8 text, as the manifest stores it.</summary>
    /// <param name="text">Content.</param>
    private static string Digest(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));

    /// <summary>Requires a verification to fail with exactly one stable code.</summary>
    /// <param name="code">Expected message.</param>
    /// <param name="action">Verification.</param>
    private static async Task Fails(string code, Func<Task> action)
    {
        try { await action(); }
        catch (InvalidDataException error) when (error.Message == code) { return; }
        throw new InvalidOperationException("Expected " + code);
    }
}
