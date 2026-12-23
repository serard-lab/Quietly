using System.Management.Automation;

namespace Quietly.Cmdlets;

/// <summary>Validates inert YAML without starting an engine or creating any file or database.</summary>
[Cmdlet(VerbsDiagnostic.Test, "QuietlyConfiguration")]
[OutputType(typeof(ConfigurationSnapshot))]
public sealed class TestQuietlyConfigurationCommand : QuietCmdlet
{
    /// <summary>Configuration path, default ~/.quietly/config.yaml.</summary>
    [Parameter(Position = 0)]
    public string? Path { get; set; }

    /// <inheritdoc />
    protected override void EndProcessing()
    {
        try {
            string resolved = ConfigurationSchema.ResolvePath(Path ?? ConfigurationService.DefaultPath(CurrentDirectory), CurrentDirectory);
            WriteObject(ConfigurationService.ValidateAsync(resolved, QuietSession.Root).GetAwaiter().GetResult());
        } catch (Exception error) when (error is not PipelineStoppedException) { Fail(error); }
    }
}
