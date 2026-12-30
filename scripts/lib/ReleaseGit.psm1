#requires -Version 7.7
Set-StrictMode -Version Latest
function Invoke-QuietReleaseGitOperation {
    <#
    .SYNOPSIS
    Runs one explicit Git operation of a release script, retaining bounded metadata lines, first value and output presence.
    .DESCRIPTION
    Shared by the release flow and the preview/release tag operator. Git runs through the checkout's quiet facade, which
    the caller imports globally beforehand. Standard error is ignored; empty standard output lines are dropped. At most
    50000 lines and 4 MiB of UTF-8 metadata are retained, and the first value is at most 4096 characters. Any failed,
    incomplete or erroring execution throws the caller's failure code once; nothing is retried.
    .PARAMETER WorkspaceRoot
    Repository Git runs in.
    .PARAMETER Label
    Execution label passed to quiet -C (for example release-flow or preview-tag).
    .PARAMETER FailureCode
    Caller-specific error code thrown when Git fails, followed by the Git subcommand and the outcome.
    .PARAMETER Arguments
    Exact native arguments; no shell expansion or implicit retries.
    .OUTPUTS
    The retained data: Value (first line), HasOutput, Lines and Bytes.
    #>
    param(
        [Parameter(Mandatory)][string]$WorkspaceRoot,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$FailureCode,
        [Parameter(Mandatory)][string[]]$Arguments
    )
    $result = quiet -AsObject -C $Label -WorkingDirectory $WorkspaceRoot -RecordDelimiter "`n" `
        -Data @{ Value = ''; HasOutput = $false; Lines = [Collections.Generic.List[string]]::new(); Bytes = 0L } -OnOutput {
            param($processEvent, $runtime)
            if ($processEvent.Stream -ne 'stdout') { return }
            $line = $processEvent.Text.TrimEnd([char[]]"`r`n")
            if (!$line.Length) { return }
            $runtime.Data.Bytes += [Text.Encoding]::UTF8.GetByteCount($line)
            if ($runtime.Data.Lines.Count -ge 50000 -or $runtime.Data.Bytes -gt 4MB) { throw 'ReleaseGitMetadataLimitExceeded' }
            $runtime.Data.Lines.Add($line)
            if (!$runtime.Data.HasOutput) {
                if ($line.Length -gt 4096) { throw 'ReleaseGitValueTooLong' }
                $runtime.Data.Value = $line
            }
            $runtime.Data.HasOutput = $true
        } -OnComplete { param($runtime) $runtime.Data } -FilePath git -ArgumentList $Arguments
    if ($result.Outcome -ne 'Success' -or $result.Execution.Native.ExitCode -ne 0 -or
        !$result.Completeness.Source -or !$result.Completeness.Analysis -or @($result.Error).Count) {
        throw "${FailureCode}: $($Arguments[0]); $($result.Outcome). No retry was attempted."
    }
    return $result.Data
}

function Add-QuietReleaseCommitPaths {
    <#
    .SYNOPSIS
    Stages exactly the version files of a release commit, refusing any other change against HEAD.
    .PARAMETER GitCommand
    Git runner receiving one argument vector, such as a caller binding of Invoke-QuietReleaseGitOperation.
    .PARAMETER Paths
    Repository-relative paths the release commit may contain.
    #>
    param([Parameter(Mandatory)][scriptblock]$GitCommand, [Parameter(Mandatory)][string[]]$Paths)
    $allowed = @($Paths)
    $changed = @((& $GitCommand @('diff', '--name-only', 'HEAD')).Lines)
    if (@($changed | Where-Object { $_ -cnotin $allowed }).Count) { throw 'ReleaseUnrelatedChangesBeforeCommit' }
    $null = & $GitCommand (@('add', '--') + $allowed)
}

Export-ModuleMember -Function 'Invoke-QuietReleaseGitOperation', 'Add-QuietReleaseCommitPaths'
