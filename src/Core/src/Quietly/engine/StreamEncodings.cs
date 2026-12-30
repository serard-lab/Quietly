using System.Management.Automation;
using System.Text;

namespace Quietly;

/// <summary>The one table of stream encodings: their exact names, and the strict decoder of each text encoding.</summary>
internal static class StreamEncodings
{
    /// <summary>Strict UTF-8 text, the default.</summary>
    internal const string Utf8 = "Utf8";
    /// <summary>Strict little-endian UTF-16 text.</summary>
    internal const string Utf16 = "Utf16";
    /// <summary>Native bytes, neither decoded nor framed.</summary>
    internal const string Bytes = "Bytes";

    /// <summary>Little-endian, without removing a byte order mark, and with an exception on an invalid or unpaired surrogate.</summary>
    private static readonly UnicodeEncoding StrictUtf16 = new(false, false, true);

    /// <summary>Exact names, in documentation order.</summary>
    internal static string[] Names => [Utf8, Utf16, Bytes];

    /// <summary>Exact name of an encoding written in any case, or null when there is none.</summary>
    /// <param name="name">Name given by a caller.</param>
    internal static string? Canonical(string? name) => Array.Find(Names, known => string.Equals(known, name, StringComparison.OrdinalIgnoreCase));

    /// <summary>True for an exact name, the only form that is stored.</summary>
    /// <param name="name">Stored name.</param>
    internal static bool IsExact(string? name) => Array.IndexOf(Names, name) >= 0;

    /// <summary>Strict encoding of a text stream, or null when the stream stays bytes.</summary>
    /// <param name="name">Exact name.</param>
    internal static Encoding? Text(string name) => name switch { Utf8 => StrictUtf8.Instance, Utf16 => StrictUtf16, _ => null };
}

/// <summary>Gives the encoding names to parameter validation and completion; PowerShell creates only a public type.</summary>
public sealed class StreamEncodingNames : IValidateSetValuesGenerator
{
    /// <inheritdoc />
    public string[] GetValidValues() => StreamEncodings.Names;
}
