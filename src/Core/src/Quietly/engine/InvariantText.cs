using System.Globalization;

namespace Quietly;

/// <summary>Invariant text of any value, never null.</summary>
internal static class InvariantText
{
    /// <summary>Formats a value with the invariant culture.</summary>
    /// <remarks>Null, and a value whose own text is null, become the empty string.</remarks>
    /// <param name="value">Value to format; a PowerShell wrapper is formatted as such, so callers unwrap first when needed.</param>
    /// <returns>Invariant text of the value.</returns>
    internal static string Of(object? value) => Convert.ToString(value, CultureInfo.InvariantCulture) ?? "";
}
