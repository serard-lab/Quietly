using System.Management.Automation;

namespace Quietly.Cmdlets;

/// <summary>Creates a compiled local framer without IPC or per-byte PowerShell dispatch.</summary>
[Cmdlet(VerbsCommon.New, "QuietByteRecordFramer")]
[OutputType(typeof(ByteRecordFramer))]
public sealed class NewQuietByteRecordFramerCommand : PSCmdlet
{
    /// <summary>Exact record delimiter byte.</summary>
    [Parameter] public byte Delimiter { get; set; } = 10;

    /// <summary>Guard on the size of one record; none unless the caller sets one.</summary>
    [Parameter] [ValidateRange(1, int.MaxValue)] public int MaxRecordBytes { get; set; } = RequestLimits.NoRecordLimit;

    /// <inheritdoc />
    protected override void EndProcessing() => WriteObject(new ByteRecordFramer(Delimiter, MaxRecordBytes));
}
