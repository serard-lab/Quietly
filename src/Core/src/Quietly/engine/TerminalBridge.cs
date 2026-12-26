using System.Security.Cryptography;

namespace Quietly;

/// <summary>Owns a verified executable copy without modifying an installed, possibly read-only module.</summary>
internal sealed class TerminalBridge : IAsyncDisposable
{
    /// <summary>Private directory owned by this engine alone; contains executable code, never native output.</summary>
    private string? directory;
    /// <summary>Verified path reused for this engine session.</summary>
    private string? executable;

    /// <summary>Copies the bundled bridge to an owner-only executable location after verifying its bytes.</summary>
    /// <param name="moduleRoot">Installed Core module directory, which remains unchanged.</param>
    internal async Task<string> GetAsync(string moduleRoot)
    {
        if (OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("UnixBridgeOnly");
        // Stryker disable all : everything past the Windows guard runs only on Unix, which this host cannot run
        if (executable != null) return executable;
        string bundled = Path.Combine(moduleRoot, "resources", "transport", System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier, "quietly-pty");
        if (!File.Exists(bundled)) throw new PlatformNotSupportedException("TransportUnavailable");
        string expected = (await File.ReadAllTextAsync(bundled + ".sha256", System.Text.Encoding.UTF8)).Trim();
        directory ??= PrivateDirectory.Create("quietly-code-");
        string destination = Path.Combine(directory, "quietly-pty");
        var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write, Share = FileShare.None, Options = FileOptions.Asynchronous, UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite };
        await using (var source = File.OpenRead(bundled))
        await using (var output = new FileStream(destination, options)) await source.CopyToAsync(output);
        // Only the private copy runs, so only the copy is verified; a mismatch leaves nothing behind.
        bool intact;
        await using (var copied = File.OpenRead(destination))
            intact = Convert.ToHexString(await SHA256.HashDataAsync(copied)).Equals(expected, StringComparison.OrdinalIgnoreCase);
        if (!intact) { File.Delete(destination); throw new InvalidDataException("TransportIntegrityFailed"); }
        File.SetUnixFileMode(destination, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        executable = destination;
        return executable;
        // Stryker restore all
    }

    /// <summary>Removes only this engine's private executable directory after its invocations have stopped.</summary>
    // Stryker disable once Block : only Unix creates the directory, so on Windows there is nothing to remove or forget
    public ValueTask DisposeAsync()
    {
        // Stryker disable once all : only Unix creates the directory, so on Windows it is always null here
        if (directory != null && Directory.Exists(directory)) Directory.Delete(directory, true);
        executable = null; directory = null;
        return ValueTask.CompletedTask;
    }
}
