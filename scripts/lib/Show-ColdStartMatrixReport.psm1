#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunLog.psm1')) -DisableNameChecking -ErrorAction Stop
function Invoke-QuietScriptShowColdStartMatrixReport {
<#
.SYNOPSIS
Renders every cold-start A/B report found on disk (Windows and every Linux container run) as one table, without
rerunning any measurement. Repeatable: re-run any time after Invoke-ColdStartMatrix.ps1 (or any individual gate)
to see the current state of artifacts/coldstart and artifacts/coldstart-containers.

.DESCRIPTION
Invoke-ColdStartGate.ps1 writes one ab-*.json straight into -ArtifactsDirectory for a local (Windows) run.
Invoke-ContainerColdStart.ps1 writes one per container run instead, copied back under its own run directory as
<run>/guest/ab-*.json. This script finds every one of those across both locations, parses each independently
(a report that fails to parse or is missing an expected field is reported as a row-level error, not a hard
failure of the whole render), and prints one row per report — most recent first — plus a footprint table.

.PARAMETER ArtifactsDirectory
Directory holding local (Windows) ab-*.json reports, searched flat.

.PARAMETER ContainersDirectory
Directory holding one subdirectory per container run, each with its own guest/ab-*.json, searched recursively.

.PARAMETER Pattern
Filename glob applied in both locations.

.EXAMPLE
./scripts/Show-ColdStartMatrixReport.ps1
#>
[CmdletBinding()]
param(
    [string]$ArtifactsDirectory = ([IO.Path]::Combine((Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),'artifacts/coldstart')),
    [string]$ContainersDirectory = ([IO.Path]::Combine((Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),'artifacts/coldstart-containers')),
    [ValidateNotNullOrEmpty()][string]$Pattern = 'ab-*.json'
)
$ErrorActionPreference = 'Stop'
foreach ($module in 'RunEncoding', 'RunFormat') { Import-Module ([IO.Path]::Combine(([IO.Path]::GetDirectoryName($PSScriptRoot)),"lib/$module.psm1")) -DisableNameChecking -ErrorAction Stop }

function Get-ColdStartMatrixReportFiles {
    <#
    .SYNOPSIS
    Finds every local and containerized A/B report file on disk, each tagged with its originating target label.
    .PARAMETER ArtifactsDirectory
    Local (Windows) report directory, searched flat.
    .PARAMETER ContainersDirectory
    Container run root, searched recursively for guest/<Pattern>.
    .PARAMETER Pattern
    Filename glob.
    #>
    param([Parameter(Mandatory)][string]$ArtifactsDirectory, [Parameter(Mandatory)][string]$ContainersDirectory, [Parameter(Mandatory)][string]$Pattern)
    $found = @()
    if (Test-Path -LiteralPath $ArtifactsDirectory -PathType Container) {
        foreach ($file in Get-ChildItem -LiteralPath $ArtifactsDirectory -Filter $Pattern -File -ErrorAction SilentlyContinue) {
            $found += [pscustomobject]@{ Target = 'windows (local)'; Path = $file.FullName; WrittenUtc = $file.LastWriteTimeUtc }
        }
    }
    # -Directory yields nothing for a missing path or a file, so the container root needs no separate guard.
    foreach ($run in Get-ChildItem -LiteralPath $ContainersDirectory -Directory -ErrorAction SilentlyContinue) {
        $guest = [IO.Path]::Combine($run.FullName,'guest')
        if (-not (Test-Path -LiteralPath $guest -PathType Container)) { continue }
        foreach ($file in Get-ChildItem -LiteralPath $guest -Filter $Pattern -File -ErrorAction SilentlyContinue) {
            $found += [pscustomobject]@{ Target = $run.Name; Path = $file.FullName; WrittenUtc = $file.LastWriteTimeUtc }
        }
    }
    return @($found | Sort-Object WrittenUtc -Descending)
}

function Format-RunMatrixVerdictCell {
    <#
    .SYNOPSIS
    Renders one phase's verdict and signed median difference as a single compact cell.
    .PARAMETER Entry
    One Summary.<phase> entry (Verdict + Difference.Median), or $null when the phase is missing from this report.
    #>
    param($Entry)
    if ($null -eq $Entry) { return '-' }
    $sign = if ($Entry.Difference.Median -ge 0) { '+' }
    return "$($Entry.Verdict) ($sign$(Format-RunDuration $Entry.Difference.Median))"
}

$files = @(Get-ColdStartMatrixReportFiles -ArtifactsDirectory $ArtifactsDirectory -ContainersDirectory $ContainersDirectory -Pattern $Pattern)

''
"Project: Quietly | Task: cold-start matrix report (every run on disk)"
"Local reports: $ArtifactsDirectory"
"Container reports: $ContainersDirectory"
''

if ($files.Count -eq 0) { "No report matching '$Pattern' found under either location."; return }

$summaryRows = @()
$footprintRows = @()
# A report may leave out a phase or a section, which renders as '-': strict mode refuses a read of an absent member.
$field = { param($Value, [string]$Name) if ($null -ne $Value) { $Value.PSObject.Properties[$Name]?.Value } }
foreach ($file in $files) {
    try {
        $report = Read-RunTextFile -Path $file.Path | ConvertFrom-Json
        $parameters = & $field $report 'Parameters'
        $baselineLabel = & $field $parameters 'BaselineLabel'
        $candidateLabel = & $field $parameters 'CandidateLabel'
        $rid = & $field (& $field $report 'Environment') 'RuntimeIdentifier'
        $summary = & $field $report 'Summary'
        $footprint = & $field $report 'Footprint'
        $summaryRows += , @(
            $file.WrittenUtc.ToString('yyyy-MM-dd HH:mm'),
            $file.Target,
            "$baselineLabel vs. $candidateLabel",
            $(if ($rid) { $rid } else { '-' }),
            (Format-RunMatrixVerdictCell (& $field $summary 'Import')),
            (Format-RunMatrixVerdictCell (& $field $summary 'First call')),
            (Format-RunMatrixVerdictCell (& $field $summary 'Second call'))
        )
        $footprintRows += , @(
            $file.Target,
            (Format-RunDataSize (& $field $footprint 'DifferenceBytes') -Signed),
            (Format-RunDataSize (& $field $footprint 'HostedDifferenceBytes') -Signed),
            (Format-RunDataSize (& $field $footprint 'PackageDifferenceBytes') -Signed)
        )
    }
    catch {
        $summaryRows += , @($file.WrittenUtc.ToString('yyyy-MM-dd HH:mm'), $file.Target, "unreadable: $_", '-', '-', '-', '-')
    }
}

Format-RunTable -Headers @('Run', 'Target', 'Baseline vs. candidate', 'RID', 'Import', 'First call', 'Second call') -Rows $summaryRows
''
"Footprint differences (candidate - baseline): on-disk, hosted path only, and .nupkg when measured."
Format-RunTable -Headers @('Target', 'On disk Δ', 'Hosted path Δ', 'Package Δ') -Rows $footprintRows -RightAligned @(1, 2, 3)
''
"$($files.Count) report(s) found."

}
Export-ModuleMember -Function 'Invoke-QuietScriptShowColdStartMatrixReport'
