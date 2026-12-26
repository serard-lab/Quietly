namespace Quietly;

/// <summary>Compares file-system path keys as the host's file system does.</summary>
internal static class PathKeys
{
    /// <summary>The host's comparer: case-insensitive on Windows, exact elsewhere.</summary>
    internal static StringComparer Comparer { get; } = For(OperatingSystem.IsWindows());

    /// <summary>Chooses the comparer of one file-system family, so either family is testable on any host.</summary>
    /// <param name="windows">True for Windows path rules.</param>
    internal static StringComparer For(bool windows) => windows ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
}
