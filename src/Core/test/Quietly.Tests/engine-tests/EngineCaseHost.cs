using System.Reflection;

/// <summary>How a case starts this runner again as a child process.</summary>
/// <remarks>
/// The console runner is its own host: <c>dotnet QuietCli.Engine.Tests.dll</c>. An in-process adapter, such as the
/// MSTest project that Stryker.NET drives, runs inside a test host instead, and sets both values before any case.
/// </remarks>
internal static class EngineCaseHost
{
    /// <summary>Executable that runs this runner: the current process unless an adapter replaced it.</summary>
    internal static string FileName { get; set; } = Environment.ProcessPath!;

    /// <summary>Arguments placed before the runner's own: this assembly when the host is the dotnet muxer.</summary>
    internal static IReadOnlyList<string> PrefixArguments { get; set; } =
        Path.GetFileNameWithoutExtension(Environment.ProcessPath!).Equals("dotnet", StringComparison.OrdinalIgnoreCase)
            ? [Assembly.GetExecutingAssembly().Location]
            : [];
}
