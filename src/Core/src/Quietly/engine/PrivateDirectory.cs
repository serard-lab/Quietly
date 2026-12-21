using System.Security.Cryptography;

namespace Quietly;

/// <summary>Creates private terminal-control directories; never stores native output.</summary>
internal static class PrivateDirectory
{
    /// <summary>Creates a new owner-only temporary directory for a terminal control socket.</summary>
    /// <param name="prefix">prefix for this native operation.</param>
    internal static string Create(string prefix)
    {
        string path = Path.Combine(Path.GetTempPath(), prefix + Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(16)));
        RecallPrivateFiles.CreateDirectory(path);
        return path;
    }
}
