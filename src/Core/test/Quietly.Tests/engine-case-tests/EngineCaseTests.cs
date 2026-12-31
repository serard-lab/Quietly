using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.VisualStudio.TestTools.UnitTesting;

// The cases share process-wide state (the SQLite native directory, runspaces, temporary roots): one at a time.
[assembly: DoNotParallelize]

namespace Quietly.EngineCaseTests;

/// <summary>Exposes every case of the engine runner as one MSTest test.</summary>
/// <remarks>
/// Stryker.NET needs a VSTest project and maps each mutant to the tests that reach it. This adapter lists the cases of
/// the four runner modes with <c>--list</c>, keeps each name once, and runs one case per test in this process with
/// <c>--case</c>. The runner and its modes stay the only definition of the cases.
/// </remarks>
[TestClass]
public sealed class EngineCaseTests
{
    /// <summary>One row per distinct case: its runner mode, then its name.</summary>
    public static IEnumerable<object[]> Cases => EngineCaseCatalog.List();

    /// <summary>Names a row after its mode and its case.</summary>
    /// <param name="method">The test method.</param>
    /// <param name="row">The mode and the case name.</param>
    /// <returns>The display name.</returns>
    public static string CaseName(MethodInfo method, object[] row) => row[0] + ": " + row[1];

    /// <summary>Runs one case alone and fails with its own error.</summary>
    /// <param name="mode">Runner mode that declares the case.</param>
    /// <param name="name">Exact case name.</param>
    [TestMethod]
    [DynamicData(nameof(Cases), DynamicDataDisplayName = nameof(CaseName))]
    public async Task Case(string mode, string name) => await EngineCaseCatalog.RunAsync(mode, name);
}

/// <summary>Builds the runner arguments of each mode and runs or lists its cases in this process.</summary>
internal static class EngineCaseCatalog
{
    /// <summary>Runner modes, in the order that decides which mode owns a case declared by several.</summary>
    internal static readonly string[] Modes = ["default", "configuration", "recall", "telemetry"];

    /// <summary>Longest run of one case or one listing.</summary>
    /// <remarks>
    /// Stryker.NET stops a whole test session, which runs the cases of several mutants, 600 seconds after their measured
    /// duration. A mutant that stalls a case fails that case at this bound and counts as killed, as long as the stalled cases of
    /// the session together stay below those 600 seconds.
    /// </remarks>
    internal static readonly TimeSpan CaseBound = TimeSpan.FromSeconds(40);

    /// <summary>Lists the distinct cases of every mode.</summary>
    /// <returns>Rows of mode and name, each name once.</returns>
    internal static IEnumerable<object[]> List()
    {
        UseDotnetHost();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var rows = new List<object[]>();
        foreach (string mode in Modes)
        {
            using JsonDocument summary = Run([.. Arguments(mode), "--list"]).GetAwaiter().GetResult();
            foreach (JsonElement item in summary.RootElement.GetProperty("Cases").EnumerateArray())
            {
                string name = item.GetProperty("Name").GetString()!;
                if (seen.Add(name)) rows.Add([mode, name]);
            }
        }
        if (rows.Count == 0) throw new InvalidOperationException("EngineCasesNoneListed");
        return rows;
    }

    /// <summary>Runs one case and throws when it did not pass.</summary>
    /// <param name="mode">Runner mode that declares the case.</param>
    /// <param name="name">Exact case name; a wildcard character in it may select more cases, never fewer.</param>
    internal static async Task RunAsync(string mode, string name)
    {
        UseDotnetHost();
        using JsonDocument summary = await Run([.. Arguments(mode), "--case", name]);
        JsonElement? own = null;
        foreach (JsonElement item in summary.RootElement.GetProperty("Cases").EnumerateArray())
        {
            if (item.GetProperty("Name").GetString() == name) own = item.Clone();
            else if (item.GetProperty("State").GetString() != "Passed") throw new AssertFailedException("EngineCaseNeighbourFailed: " + item.GetProperty("Name").GetString());
        }
        if (own is null) throw new AssertFailedException("EngineCaseNotRun: " + name);
        if (own.Value.GetProperty("State").GetString() != "Passed") throw new AssertFailedException((own.Value.TryGetProperty("Error", out JsonElement error) ? error.GetString() : null) ?? "EngineCaseFailed");
    }

    /// <summary>Returns the runner arguments of one mode, built from the module under test.</summary>
    /// <param name="mode">Runner mode.</param>
    /// <returns>Native directory, mode switch and inputs.</returns>
    internal static string[] Arguments(string mode)
    {
        string root = Environment.GetEnvironmentVariable("QUIETLY_ENGINE_CASES_MODULE_ROOT") is { Length: > 0 } value ? value : throw new InvalidOperationException("EngineCasesModuleRootRequired");
        string native = Path.Combine(root, "resources", "runtime", "runtimes", RuntimeInformation.RuntimeIdentifier, "native");
        string yaml = Path.Combine(root, "resources", "yaml", "YamlDotNet.dll");
        return mode switch
        {
            "default" => [native],
            "configuration" => [native, "--configuration-delivery-only", yaml],
            "recall" => ["--recall-only"],
            "telemetry" => [native, "--telemetry-only"],
            _ => throw new ArgumentOutOfRangeException(nameof(mode), mode, "EngineCaseModeUnknown"),
        };
    }

    /// <summary>Runs the runner in this process and parses its summary line.</summary>
    /// <param name="arguments">Runner arguments.</param>
    /// <returns>The parsed summary.</returns>
    private static async Task<JsonDocument> Run(string[] arguments)
    {
        using var output = new StringWriter();
        // A case runs on the pool, so a stall that never yields still ends at the bound.
        Task<int> run = Task.Run(() => Program.RunAsync(arguments, output));
        try { _ = await run.WaitAsync(CaseBound); }
        catch (TimeoutException) { throw new AssertFailedException("EngineCaseTimedOut: " + string.Join(' ', arguments)); }
        string line = output.ToString().Trim();
        return JsonDocument.Parse(line);
    }

    /// <summary>Makes a case that starts the runner again use the dotnet muxer and the runner assembly, not the test host.</summary>
    private static void UseDotnetHost()
    {
        string muxer = Environment.GetEnvironmentVariable("DOTNET_HOST_PATH") is { Length: > 0 } host
            ? host
            : Path.GetFullPath(Path.Combine(RuntimeEnvironment.GetRuntimeDirectory(), "..", "..", "..", OperatingSystem.IsWindows() ? "dotnet.exe" : "dotnet"));
        EngineCaseHost.FileName = muxer;
        EngineCaseHost.PrefixArguments = [typeof(EngineCaseHost).Assembly.Location];
    }
}
