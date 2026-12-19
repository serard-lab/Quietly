#requires -Version 7.6
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunLog.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-ColdStartProgressInterval {
    <#
    .SYNOPSIS
    Spaces campaign progress updates by whole pairs, reporting every pair for short runs.
    .PARAMETER Total
    Number of warm-up and measured pairs combined.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([int]$Total)
    return [Math]::Max(1, [int][Math]::Floor($Total / 20))
}

function Get-ColdStartRemainingMilliseconds {
    <#
    .SYNOPSIS
    Estimates the time still needed from the mean duration of a completed pair.
    .PARAMETER Elapsed
    Milliseconds elapsed since the campaign began.
    .PARAMETER Completed
    Number of pairs completed at the time of this progress update.
    .PARAMETER Total
    Planned number of warm-up and measured pairs combined.
    #>
    [CmdletBinding()]
    [OutputType([double])]
    param([double]$Elapsed, [int]$Completed, [int]$Total)
    return $Elapsed / $Completed * ($Total - $Completed)
}

function Invoke-QuietScriptMeasureColdStart {
<#
.SYNOPSIS
Compares the cold-start cost of two QuietCli Core module builds with interleaved, fresh-process, paired runs.

.DESCRIPTION
Every sample starts a new `pwsh -NoProfile` child from the current PowerShell installation and reads
the child's measurement line. The child imports the module under test, then times a first and a second `quiet` call
of a light native command. Baseline and candidate runs alternate (the order inside each pair is randomized with a
fixed seed) so machine drift hits both variants. A pair with a failed run is discarded whole (never retried).

The verdict uses a seeded percentile bootstrap of the median of paired differences (candidate minus baseline): the
difference is "faster" or "slower" only when the confidence interval excludes zero. Results go to standard output,
leveled logs and counters to standard error. With -ProfileImport, one extra child per variant imports the module
under the pinned PSProfiler and a top-50 JSON report is written (profiled runs are never part of the samples).

Also reports each variant's on-disk footprint: the total size, in bytes, of every file under its manifest's
directory, plus a narrower hosted-path size covering only the CLR/RID slot this process actually loads,
including a matching ReadyToRun child when selected, since the full footprint includes every bundled RID whether or not it is
used. This is a static build-artifact measurement, not a timed sample — it exists because a ReadyToRun build
trades a larger on-disk footprint (embedded native code) for a smaller first-call cost, and that tradeoff should be
visible next to the timing verdict, not just assumed. With -MeasurePackageSize, also packages each variant with
Compress-PSResource and reports the resulting .nupkg size, since compression does not always track the raw
on-disk difference.

.PARAMETER BaselineModule
Module manifest of the reference build.

.PARAMETER CandidateModule
Module manifest of the compared build, for example a temporary copy holding a ReadyToRun engine.

.PARAMETER BaselineLabel
Display name of the reference build.

.PARAMETER CandidateLabel
Display name of the compared build.

.PARAMETER Runs
Measured pairs.

.PARAMETER Warmup
Discarded pairs executed first.

.PARAMETER ChildCommand
Native command and arguments timed by the child, executable first.

.PARAMETER Seed
Seed of the pair-order generator and of the bootstrap.

.PARAMETER RunTimeoutSeconds
Deadline of one child run.

.PARAMETER MaxFailedPairs
Failed pairs tolerated before the campaign aborts.

.PARAMETER BootstrapResamples
Bootstrap resamples per phase.

.PARAMETER Confidence
Two-sided confidence level of the interval.

.PARAMETER ProfileImport
Also profiles one import per variant with PSProfiler.

.PARAMETER ProfilerModulePath
Pinned Profiler manifest; found automatically in the QuietCli2 cache when omitted.

.PARAMETER ProfileDirectory
Directory receiving the PSProfiler reports.

.PARAMETER MeasurePackageSize
Also packages each variant with Compress-PSResource and reports the resulting .nupkg size. Off by default: it
requires a real, publishable module manifest (name, version, GUID, author), which a minimal test fixture manifest
is not, and it is slower than the raw on-disk footprint that is always reported.

.PARAMETER OutputPath
Optional UTF-8 JSON file receiving parameters, environment, counters and every raw pair.

.PARAMETER LogLevel
Minimum level written to the console log.

.PARAMETER LogPath
Optional log file.

.EXAMPLE
./scripts/Invoke-RunProfile.ps1 coldstart-100 -Arguments @{ CandidateModule = 'C:\tmp\r2r\FrenchExDev2.QuietCli.Core.PoSh.psd1' }
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$BaselineModule = ([IO.Path]::Combine((Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent),'src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/FrenchExDev2.QuietCli.Core.PoSh.psd1')),
    [Parameter(Mandatory)][string]$CandidateModule,
    [ValidateNotNullOrEmpty()][string]$BaselineLabel = 'baseline',
    [ValidateNotNullOrEmpty()][string]$CandidateLabel = 'candidate',
    [ValidateRange(3, 100000)][int]$Runs = 30,
    [ValidateRange(0, 1000)][int]$Warmup = 2,
    [ValidateNotNullOrEmpty()][string[]]$ChildCommand,
    [int]$Seed = 20261107,
    [ValidateRange(10, 3600)][int]$RunTimeoutSeconds = 120,
    [ValidateRange(0, 100000)][int]$MaxFailedPairs = 5,
    [ValidateRange(100, 1000000)][int]$BootstrapResamples = 2000,
    [ValidateRange(0.5, 0.9999)][double]$Confidence = 0.95,
    [switch]$ProfileImport,
    [string]$ProfilerModulePath,
    [string]$ProfileDirectory = ([IO.Path]::Combine(([IO.Path]::GetTempPath()),'QuietCli2-coldstart-profiles')),
    [switch]$MeasurePackageSize,
    [string]$OutputPath,
    [ValidateSet('Trace', 'Debug', 'Info', 'Warn', 'Error', 'Off')][string]$LogLevel = 'Info',
    [string]$LogPath
)
    $null = $ProfileDirectory
    $null = $ProfilerModulePath
    $null = $RunTimeoutSeconds
# The platform default is set here rather than in param(), where coverage cannot observe it.
if (!$PSBoundParameters.ContainsKey('ChildCommand')) { $ChildCommand = if ($IsWindows) { @([IO.Path]::Combine([Environment]::SystemDirectory, 'cmd.exe'), '/d', '/c', 'exit', '0') } else { @('true') } } # coverage: windows-only
if(!$PSCmdlet.ShouldProcess(([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../Measure-ColdStart.ps1'))),'Execute automation: Measure-ColdStart')){return}
$ErrorActionPreference = 'Stop'
foreach ($module in 'RunFormat', 'RunStatistics', 'RunProfiler', 'RunEncoding', 'RunColdStart') { Import-Module ([IO.Path]::Combine(([IO.Path]::GetDirectoryName($PSScriptRoot)),"lib/$module.psm1")) -DisableNameChecking -ErrorAction Stop }
$logger = New-RunLogger -Level $LogLevel -Component 'coldstart' -LogPath $LogPath
$clock = [Diagnostics.Stopwatch]::StartNew()
$powerShell = [IO.Path]::Combine($PSHOME, $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })) # coverage: windows-only

function Get-WorkerScript {
    <#
    .SYNOPSIS
    Builds the child script that imports one module and times its first and second quiet call.
    .PARAMETER Module
    Manifest path imported by the child.
    .PARAMETER Command
    Native command and arguments the child runs through quiet.
    #>
    param([string]$Module, [string[]]$Command)
    $commandJson = ConvertTo-RunSingleQuoted (ConvertTo-Json -InputObject @($Command) -Compress)
    return @"
`$ErrorActionPreference = 'Stop'
`$env:QUIETCLI_TRACKING = '0'
`$env:QUIETCLI_RECALL = '0'
`$culture = [Globalization.CultureInfo]::InvariantCulture
`$stage = 'import'
`$call = `$null
try {
    `$watch = [Diagnostics.Stopwatch]::StartNew()
    Import-Module $(ConvertTo-RunSingleQuoted $Module) -Force
    `$import = `$watch.Elapsed.TotalMilliseconds
    `$child = @(ConvertFrom-Json $commandJson)
    `$stage = 'first-call'
    `$watch.Restart()
    `$call = quiet -AsObject -Output { param(`$event, `$runtime) } -Complete { param(`$runtime) } @child
    `$firstMs = `$watch.Elapsed.TotalMilliseconds
    if (`$call.Outcome -ne 'Success') { throw 'ChildCommandFailed' }
    `$call = `$null
    `$stage = 'second-call'
    `$watch.Restart()
    `$call = quiet -AsObject -Output { param(`$event, `$runtime) } -Complete { param(`$runtime) } @child
    `$secondMs = `$watch.Elapsed.TotalMilliseconds
    if (`$call.Outcome -ne 'Success') { throw 'ChildCommandFailed' }
    [string]::Format(`$culture, 'RESULT {0:F3} {1:F3} {2:F3}', `$import, `$firstMs, `$secondMs)
} catch {
    `$code = (@(`$call.Error)[0]).Code
    if (`$code -cnotmatch '^[A-Za-z][A-Za-z0-9_]{0,63}$') { `$code = `$_.Exception.GetType().Name }
    [Console]::Error.WriteLine('COLDSTART-FAILURE ' + `$stage + ' code=' + `$code)
    exit 1
}
"@
}

function Get-ProfiledWorkerScript {
    <#
    .SYNOPSIS
    Builds the child script that imports one module under PSProfiler and prints the report path.
    .PARAMETER Module
    Manifest path imported under the profiler.
    .PARAMETER Label
    Report label.
    #>
    param([string]$Module, [string]$Label)
    $library = [IO.Path]::Combine($PSScriptRoot,'RunProfiler.psm1')
    $importCode = ConvertTo-RunSingleQuoted "Import-Module $(ConvertTo-RunSingleQuoted $Module) -Force"
    return @"
`$ErrorActionPreference = 'Stop'
`$env:QUIETCLI_TRACKING = '0'
`$env:QUIETCLI_RECALL = '0'
Import-Module $(ConvertTo-RunSingleQuoted $library)
`$path = Invoke-RunProfiled -ScriptBlock ([scriptblock]::Create($importCode)) -OutputDirectory $(ConvertTo-RunSingleQuoted $ProfileDirectory) -Label $(ConvertTo-RunSingleQuoted $Label) -ProfilerModulePath $(ConvertTo-RunSingleQuoted $ProfilerModulePath)
"PROFILE `$path"
"@
}

function Invoke-BenchmarkChild {
    <#
    .SYNOPSIS
    Runs the current PowerShell executable in a fresh process and returns the fields following its marker.
    .PARAMETER Worker
    Child script.
    .PARAMETER Marker
    Prefix of the output line carrying the result.
    #>
    param([string]$Worker, [string]$Marker)
    $logger.Increment('run.started')
    $state = @{ Marker = $Marker; Line = $null; Matches = 0; FailureStage = $null; FailureCode = $null }
    try {
        $result = Invoke-CiProcess -FilePath $powerShell -ArgumentList @('-NoProfile', '-NonInteractive', '-Command', $Worker) `
            -TimeoutSeconds $RunTimeoutSeconds -State $state -OnOutput {
                param($record, $state)
                if ($record.Stream -ceq 'stdout' -and $record.Text.StartsWith($state.Marker + ' ', [StringComparison]::Ordinal)) {
                    $state.Line = $record.Text.Trim()
                    $state.Matches++
                }
                elseif ($record.Stream -ceq 'stderr' -and $record.Text -cmatch '^COLDSTART-FAILURE (import|first-call|second-call) code=([A-Za-z][A-Za-z0-9_]{0,63})$') {
                    $state.FailureStage = $Matches[1]
                    $state.FailureCode = $Matches[2]
                }
            }
    }
    catch {
        $logger.Increment('run.failed')
        throw "ChildRunFailed: launch=$($_.Exception.Message)"
    }
    if ($result.Outcome -ne 'Success' -or $state.Matches -ne 1) {
        $logger.Increment('run.failed')
        throw "ChildRunFailed: outcome=$($result.Outcome) exit=$($result.ExitCode) marker=$Marker count=$($state.Matches) stage=$($state.FailureStage) code=$($state.FailureCode)"
    }
    $logger.Increment('run.succeeded')
    return @($state.Line.Split(' ') | Select-Object -Skip 1)
}

function Invoke-ColdRun {
    <#
    .SYNOPSIS
    Measures one variant: returns import, first-call and second-call times in milliseconds.
    .PARAMETER Worker
    Child script produced by Get-WorkerScript.
    #>
    param([string]$Worker)
    $fields = Invoke-BenchmarkChild -Worker $Worker -Marker 'RESULT'
    return ConvertFrom-RunColdSample $fields
}

# Test-Path and .NET resolve relative paths differently (PowerShell location versus process directory): use one absolute path.
$BaselineModule = [IO.Path]::GetFullPath($BaselineModule, $PWD.Path)
$CandidateModule = [IO.Path]::GetFullPath($CandidateModule, $PWD.Path)
foreach ($module in @($BaselineModule, $CandidateModule)) { if (-not (Test-Path -LiteralPath $module -PathType Leaf)) { throw "ModuleManifestNotFound: $module" } }

$variants = @(
    @{ Label = $BaselineLabel; Module = $BaselineModule }
    @{ Label = $CandidateLabel; Module = $CandidateModule }
)
foreach ($variant in $variants) {
    $variant.Worker = Get-WorkerScript $variant.Module $ChildCommand
    $variant.FootprintBytes = Get-RunModuleFootprintBytes -ManifestPath $variant.Module
    $variant.HostedBytes = Get-RunModuleHostedPathBytes -ManifestPath $variant.Module
    $variant.PackageBytes = if ($MeasurePackageSize) { $logger.Time("package.$($variant.Label)", { Get-RunModulePackageBytes -ManifestPath $variant.Module }) }
}
$baseVariant, $candidateVariant = $variants
$logger.Info("baseline '$BaselineLabel' = $($baseVariant.Module) ($(Format-RunDataSize $baseVariant.FootprintBytes) on disk$(if ($MeasurePackageSize) { ", $(Format-RunDataSize $baseVariant.PackageBytes) packaged" }))")
$logger.Info("candidate '$CandidateLabel' = $($candidateVariant.Module) ($(Format-RunDataSize $candidateVariant.FootprintBytes) on disk$(if ($MeasurePackageSize) { ", $(Format-RunDataSize $candidateVariant.PackageBytes) packaged" }))")
$logger.Info("plan: $Warmup warm-up + $Runs measured pairs, seed $Seed, child '$($ChildCommand -join ' ')'")

$random = [Random]::new($Seed)
$pairs = [Collections.Generic.List[object]]::new()
$total = $Warmup + $Runs
$reportEvery = Get-ColdStartProgressInterval -Total $total
for ($pair = 1; $pair -le $total; $pair++) {
    $measured = $pair -gt $Warmup
    $order = if ($random.Next(2) -eq 0) { @(0, 1) } else { @(1, 0) }
    $logger.Trace("pair $pair order $($order -join ',')")
    try {
        $results = @{}
        foreach ($index in $order) { $results[$index] = Invoke-ColdRun $variants[$index].Worker }
        if ($measured) {
            $pairs.Add([pscustomobject]@{ Baseline = $results[0]; Candidate = $results[1] })
            $logger.Increment('pair.measured')
            $logger.Debug(('pair {0}: import {1:F0}/{2:F0}ms first {3:F0}/{4:F0}ms' -f $pair, $results[0].Import, $results[1].Import, $results[0].First, $results[1].First))
        }
        else { $logger.Increment('pair.warmup') }
    }
    catch {
        $logger.Increment('pair.discarded')
        $logger.Warn("pair $pair discarded: $($_.Exception.Message)")
        if ($logger.Get('pair.discarded') -gt $MaxFailedPairs) { $logger.Error("more than $MaxFailedPairs failed pairs, aborting"); throw }
    }
    if ($pair % $reportEvery -eq 0 -or $pair -eq $total) {
        $elapsedMs = $clock.Elapsed.TotalMilliseconds
        $remainingMs = Get-ColdStartRemainingMilliseconds -Elapsed $elapsedMs -Completed $pair -Total $total
        $logger.Info("pair $pair/$total, elapsed $(Format-RunDuration $elapsedMs), remaining about $(Format-RunDuration $remainingMs)")
    }
}
if ($pairs.Count -lt 3) { throw "TooFewMeasuredPairs: $($pairs.Count)" }

$phases = [ordered]@{ 'Import' = 'Import'; 'First call' = 'First'; 'Second call' = 'Second' }
$distributionRows = [Collections.Generic.List[object]]::new()
$pairedRows = [Collections.Generic.List[object]]::new()
$summary = [ordered]@{}
foreach ($phase in $phases.GetEnumerator()) {
    $base = [double[]]@($pairs | ForEach-Object { $_.Baseline.($phase.Value) })
    $cand = [double[]]@($pairs | ForEach-Object { $_.Candidate.($phase.Value) })
    $differences = [double[]]@(foreach ($sample in $pairs) { $sample.Candidate.($phase.Value) - $sample.Baseline.($phase.Value) })
    $baseStats = Get-RunSummary $base
    $candStats = Get-RunSummary $cand
    $interval = $logger.Time("bootstrap.$($phase.Key)", { Get-PairedBootstrapInterval -Differences $differences -Resamples $BootstrapResamples -Seed $Seed -Confidence $Confidence })
    $logger.Add('bootstrap.resamples', $BootstrapResamples)
    $verdict = Get-RunVerdict $interval
    $logger.Increment("verdict.$verdict")
    $logger.Debug("$($phase.Key): median difference $(Format-RunDuration $interval.Median), CI [$(Format-RunDuration $interval.Low), $(Format-RunDuration $interval.High)] -> $verdict")
    foreach ($row in @(@($BaselineLabel, $baseStats), @($CandidateLabel, $candStats))) {
        $distributionRows.Add(@($phase.Key, $row[0], $row[1].N, (Format-RunDuration $row[1].Median), (Format-RunDuration $row[1].Q1), (Format-RunDuration $row[1].Q3), (Format-RunDuration $row[1].Min)))
    }
    $pairedRows.Add(@($phase.Key, $interval.Pairs, (Format-RunDuration $interval.Median), (Format-RunDuration $interval.Low), (Format-RunDuration $interval.High), $verdict))
    $summary[$phase.Key] = [ordered]@{ Baseline = $baseStats; Candidate = $candStats; Difference = $interval; Verdict = $verdict }
}

$profileReports = @()
if ($ProfileImport) {
    foreach ($variant in $variants) {
        $logger.Info("profiling import of '$($variant.Label)'")
        $fields = Invoke-BenchmarkChild -Worker (Get-ProfiledWorkerScript $variant.Module "import-$($variant.Label)") -Marker 'PROFILE'
        $profileReports += ($fields -join ' ')
        $logger.Increment('profile.exported')
    }
}

$footprintDifferenceBytes = $candidateVariant.FootprintBytes - $baseVariant.FootprintBytes
$hostedDifferenceBytes = $candidateVariant.HostedBytes - $baseVariant.HostedBytes
$packageDifferenceBytes = if ($MeasurePackageSize) { $candidateVariant.PackageBytes - $baseVariant.PackageBytes }
$footprintRows = @(
    , @($BaselineLabel, (Format-RunDataSize $baseVariant.FootprintBytes), (Format-RunDataSize $baseVariant.HostedBytes), (Format-RunDataSize $baseVariant.PackageBytes))
    , @($CandidateLabel, (Format-RunDataSize $candidateVariant.FootprintBytes), (Format-RunDataSize $candidateVariant.HostedBytes), (Format-RunDataSize $candidateVariant.PackageBytes))
    , @('Difference (candidate - baseline)', (Format-RunDataSize $footprintDifferenceBytes -Signed), (Format-RunDataSize $hostedDifferenceBytes -Signed), (Format-RunDataSize $packageDifferenceBytes -Signed))
)

''
"Project: QuietCli.Core.PoSh | Task: cold-start A/B ($($pairs.Count) measured pairs, $Warmup warm-up, seed $Seed)"
"Workspace: $((Split-Path ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Parent))"
''
"Module footprint: 'On disk' is every file under the module root (every bundled RID, used or not); 'Hosted path' is only the CLR/RID slot this process actually loads, including a selected ReadyToRun child (Auto hosting); 'Package' is the .nupkg size Compress-PSResource would$(if (-not $MeasurePackageSize) { ' (run with -MeasurePackageSize to fill it, shown as - otherwise)' }) publish. Static, not a timing measurement."
Format-RunTable -Headers @('Variant', 'On disk', 'Hosted path', 'Package (.nupkg)') -Rows $footprintRows -RightAligned @(1, 2, 3)
''
Format-RunTable -Headers @('Phase', 'Variant', 'N', 'Duration (median)', 'Duration (Q1)', 'Duration (Q3)', 'Duration (min)') -Rows $distributionRows -RightAligned @(2, 3, 4, 5, 6)
''
"Paired difference (candidate minus baseline), $($Confidence * 100)% bootstrap interval of the median, $BootstrapResamples resamples"
Format-RunTable -Headers @('Phase', 'Pairs', 'Duration (median)', 'Duration (CI low)', 'Duration (CI high)', 'Verdict') -Rows $pairedRows -RightAligned @(1, 2, 3, 4)
foreach ($report in $profileReports) { "PSProfiler report: $report" }
"Total Duration: $(Format-RunDuration $clock.Elapsed.TotalMilliseconds)"

if ($OutputPath) {
    $document = [ordered]@{
        Parameters  = [ordered]@{ BaselineModule = $baseVariant.Module; CandidateModule = $candidateVariant.Module; BaselineLabel = $BaselineLabel; CandidateLabel = $CandidateLabel; Runs = $Runs; Warmup = $Warmup; ChildCommand = $ChildCommand; Seed = $Seed; BootstrapResamples = $BootstrapResamples; Confidence = $Confidence }
        Environment = [ordered]@{ MachineName = [Environment]::MachineName; PowerShell = $PSVersionTable.PSVersion.ToString(); Os = [Runtime.InteropServices.RuntimeInformation]::OSDescription; Clr = [Environment]::Version.ToString(); RuntimeIdentifier = [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier }
        Counters    = $logger.Snapshot()
        Footprint   = [ordered]@{ BaselineBytes = $baseVariant.FootprintBytes; CandidateBytes = $candidateVariant.FootprintBytes; DifferenceBytes = $footprintDifferenceBytes; BaselineHostedBytes = $baseVariant.HostedBytes; CandidateHostedBytes = $candidateVariant.HostedBytes; HostedDifferenceBytes = $hostedDifferenceBytes; BaselinePackageBytes = $baseVariant.PackageBytes; CandidatePackageBytes = $candidateVariant.PackageBytes; PackageDifferenceBytes = $packageDifferenceBytes }
        Summary     = $summary
        Pairs       = $pairs
        Profiles    = $profileReports
    }
    $outputFile = [IO.Path]::GetFullPath($OutputPath, $PWD.Path)
    # Created here, so a campaign is never lost to a missing output directory.
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($outputFile))
    Write-RunTextFile -Path $outputFile -Text ((ConvertTo-Json -InputObject $document -Depth 8) + "`n")
    $logger.Info("samples written to $outputFile")
}
$logger.Add('total.ms', [long]$clock.ElapsedMilliseconds)
foreach ($line in (Format-RunCounters $logger.Snapshot())) { $logger.Info($line) }

}
Export-ModuleMember -Function 'Invoke-QuietScriptMeasureColdStart'
