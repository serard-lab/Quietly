using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Quietly;

/// <summary>The Unix terminal bridge copy, against a synthetic module root; Windows refuses the bridge.</summary>
internal static class TerminalBridgeCases
{
    /// <summary>Registers the case of this platform.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        if (OperatingSystem.IsWindows())
        {
            await run("the terminal bridge is refused on Windows", async () =>
            {
                await using var bridge = new TerminalBridge();
                try { await bridge.GetAsync(Path.GetTempPath()); throw new Exception("A bridge was prepared on Windows"); }
                catch (PlatformNotSupportedException error) when (error.Message == "UnixBridgeOnly") { }
            });
            return;
        }
        await run("the terminal bridge runs only a verified private copy, reuses it and removes it on disposal", async () =>
        {
            // Registered outside Windows only; the guard states it for the platform analyzer.
            if (OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("UnixOnlyCase");
            string root = Path.Combine(Path.GetTempPath(), "quiet-bridge-" + Guid.NewGuid().ToString("N"));
            string bundled = Path.Combine(root, "resources", "transport", RuntimeInformation.RuntimeIdentifier, "quietly-pty");
            try
            {
                await using var bridge = new TerminalBridge();
                await Fails("TransportUnavailable", () => bridge.GetAsync(root));
                Directory.CreateDirectory(Path.GetDirectoryName(bundled)!);
                byte[] content = "#!/bin/sh\nexit 0\n"u8.ToArray();
                await File.WriteAllBytesAsync(bundled, content);
                await File.WriteAllTextAsync(bundled + ".sha256", new string('0', 64) + "\n");
                await Fails("TransportIntegrityFailed", () => bridge.GetAsync(root));
                await File.WriteAllTextAsync(bundled + ".sha256", " " + Convert.ToHexString(SHA256.HashData(content)).ToLowerInvariant() + "\n");
                string copy = await bridge.GetAsync(root);
                Require(copy != bundled && Path.GetFileName(copy) == "quietly-pty" && (await File.ReadAllBytesAsync(copy)).SequenceEqual(content), "The copy differs from the bundle");
                Require(File.GetUnixFileMode(copy) == (UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute), "The copy is not owner-only executable");
                Require(await bridge.GetAsync(root) == copy, "The verified copy was not reused");
                await bridge.DisposeAsync();
                Require(!Directory.Exists(Path.GetDirectoryName(copy)), "Disposal left the private copy");
                string again = await bridge.GetAsync(root);
                Require(again != copy && File.Exists(again), "A disposed bridge was not prepared again");
                // A private directory that is already gone leaves disposal nothing to remove.
                Directory.Delete(Path.GetDirectoryName(again)!, true);
                await bridge.DisposeAsync();
                await bridge.DisposeAsync();
            }
            finally { try { Directory.Delete(root, true); } catch (IOException) { } }
        });
    }

    /// <summary>Requires an operation to fail with exactly one stable code.</summary>
    private static async Task Fails(string code, Func<Task> action)
    {
        try { await action(); }
        catch (Exception error) when (error is InvalidDataException or PlatformNotSupportedException && error.Message == code) { return; }
        throw new Exception("Expected " + code);
    }

    /// <summary>Fails the case with a message.</summary>
    private static void Require(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }
}
