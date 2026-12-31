namespace Quietly;

/// <summary>Per-process module state shared by the compiled cmdlets; one module instance is loaded at a time.</summary>
public static class QuietSession
{
    /// <summary>Oldest module version that generated scripts and scaffolded modules accept; never above the manifest version.</summary>
    public const string MinimumVersion = "0.2.0";

    /// <summary>Guards snapshot replacement so a reader never observes a half-published value.</summary>
    private static readonly object gate = new();

    // Stryker disable once String : the module initializes the session on import, before any reader, so this default is never read
    /// <summary>Module root directory that holds <c>resources</c>, <c>lib</c> and the manifest.</summary>
    public static string Root { get; private set; } = "";

    // Stryker disable once String : the module initializes the session on import, before any reader, so this default is never read
    /// <summary>Imported module identity used by generated scripts and companion dependencies.</summary>
    public static string ModuleName { get; private set; } = "Quietly";

    /// <summary>Session configuration snapshot, read lazily from the YAML file.</summary>
    public static ConfigurationSnapshot? Configuration { get; set; }

    // Stryker disable once String : the module initializes the session on import, before any reader, so this default is never read
    /// <summary>Identity of this module session, reported by engine diagnostics.</summary>
    public static string SessionId { get; private set; } = Guid.NewGuid().ToString("N");

    /// <summary>The engine this session owns, or null while none is started.</summary>
    public static EngineConnection? Engine { get; set; }

    /// <summary>Database path of the engine currently running, or null while no engine is started.</summary>
    public static string? ActiveDatabase => Engine?.Database;

    /// <summary>Starts a fresh session for the public package.</summary>
    /// <param name="root">Module root directory.</param>
    public static void Initialize(string root) => Initialize(root, "Quietly");

    /// <summary>Starts a fresh session for the module being imported.</summary>
    /// <param name="root">Module root directory.</param>
    /// <param name="moduleName">Public package name or explicit source module identity.</param>
    public static void Initialize(string root, string moduleName)
    {
        if (!System.Text.RegularExpressions.Regex.IsMatch(moduleName, @"\A[A-Za-z][A-Za-z0-9_.-]{0,127}\z", System.Text.RegularExpressions.RegexOptions.CultureInvariant))
            throw new ArgumentException("QuietModuleNameInvalid", nameof(moduleName));
        lock (gate) {
            Root = root;
            ModuleName = moduleName;
            Configuration = null;
            Engine = null;
            SessionId = Guid.NewGuid().ToString("N");
            ResourceVerifier.Reset();
        }
    }
}
