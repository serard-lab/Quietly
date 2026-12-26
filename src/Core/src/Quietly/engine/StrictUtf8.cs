using System.Text;

namespace Quietly;

/// <summary>The engine's one UTF-8 encoding: no byte order mark on write, and an exception on invalid bytes or lone surrogates.</summary>
internal static class StrictUtf8
{
    /// <summary>Shared, stateless and thread-safe; take a decoder from it for incremental input.</summary>
    internal static readonly UTF8Encoding Instance = new(false, true);
}
