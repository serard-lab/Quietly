#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: PSProfiler integration: runs a script block under the pinned Profiler module and exports the hottest lines and functions.
<#
.SYNOPSIS
PSProfiler integration: runs a script block under the pinned Profiler module and exports the hottest lines and functions.

.DESCRIPTION
Only the checksum-pinned Profiler 4.3.0 installed by scripts/Initialize-Profilers.ps1 is accepted. PSProfiler traces
PowerShell code only; native child processes appear as the PowerShell line that waits for them.
#>

Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunEncoding.psm1')) -DisableNameChecking -ErrorAction Stop

$script:PinnedVersion = '4.3.0'
# Entry point that installs the pinned tools; a module variable so a test can run a fixture instead.
$script:ProfilerInitializer = [IO.Path]::Combine($PSScriptRoot,'../Initialize-Profilers.ps1')
# Local report category that holds the pinned tools (Get-QuietReportRoot); a module variable for the same reason.
$script:ProfilerCache = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'../../.tmp/profilers'))

function Resolve-RunProfilerModule {
    <#
    .SYNOPSIS
    Finds the pinned Profiler manifest: explicit path, then QUIETLY_PROFILER_MODULE, then the cache of the workspace.
    .PARAMETER Path
    Optional explicit manifest path.
    #>
    param([string]$Path)
    $candidates = @()
    if ($Path) { $candidates += $Path }
    elseif ($env:QUIETLY_PROFILER_MODULE) { $candidates += $env:QUIETLY_PROFILER_MODULE }
    else {
        # A missing cache lists nothing: SilentlyContinue drops the not-found error.
        $candidates += @(Get-ChildItem -LiteralPath $script:ProfilerCache -Recurse -Filter Profiler.psd1 -File -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -match '[\\/]profilers[\\/]pinned[\\/]Profiler[\\/]' } | Sort-Object LastWriteTimeUtc -Descending | ForEach-Object {$_.FullName})
    }
    foreach ($candidate in $candidates) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        $manifest = Import-PowerShellDataFile -LiteralPath $candidate
        if ($manifest.ModuleVersion -ne $script:PinnedVersion) { throw "RunProfilerVersionMismatch: expected $script:PinnedVersion, found $($manifest.ModuleVersion)" }
        return [IO.Path]::GetFullPath($candidate)
    }
    throw 'RunProfilerNotFound: run scripts/Initialize-Profilers.ps1 -OutputDirectory <cache>, then pass -ProfilerModulePath <cache>/Profiler/Profiler.psd1'
}

function Convert-RunTraceRows {
    <#
    .SYNOPSIS
    Projects Profiler line or function rows to plain, serializable records with millisecond durations.
    .PARAMETER Rows
    Rows from Top50SelfDuration or Top50FunctionSelfDuration.
    #>
    param($Rows)
    foreach ($row in @($Rows)) {
        # Line rows and function rows carry different members: strict mode refuses an absent one, so fields are read by name.
        # Profiler rows are never null.
        $field = { param([string]$Name) $row.PSObject.Properties[$Name]?.Value }
        $text = [string](& $field 'Text')
        [pscustomobject][ordered]@{
            File       = [string](& $field 'File')
            Line       = [int](& $field 'Line')
            Function   = [string](& $field 'Function')
            Module     = [string](& $field 'Module')
            HitCount   = [long](& $field 'HitCount')
            SelfMs     = [Math]::Round(([TimeSpan](& $field 'SelfDuration')).TotalMilliseconds, 3)
            DurationMs = [Math]::Round(([TimeSpan](& $field 'Duration')).TotalMilliseconds, 3)
            SelfPercent = [double](& $field 'SelfPercent')
            Text       = $(if ($text.Length -gt 200) { $text.Substring(0, 199) + '…' } else { $text })
        }
    }
}

function Invoke-RunProfiled {
    <#
    .SYNOPSIS
    Runs a script block under PSProfiler, writes the top-50 report as JSON and returns the JSON path.
    .PARAMETER ScriptBlock
    Code to profile; its pipeline output is discarded.
    .PARAMETER OutputDirectory
    Directory receiving `<Label>.profile.json`.
    .PARAMETER Label
    File-name-safe label of the profiled activity.
    .PARAMETER ProfilerModulePath
    Optional pinned Profiler manifest path.
    .PARAMETER Logger
    Optional logger (duck-typed: Info, Increment) receiving progress and counters.
    #>
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [Parameter(Mandatory)][string]$OutputDirectory,
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]{1,80}\z')][string]$Label,
        [string]$ProfilerModulePath,
        $Logger
    )
    $manifest = Resolve-RunProfilerModule $ProfilerModulePath
    Import-Module $manifest -Force -DisableNameChecking -ErrorAction Stop
    if ($Logger) { $Logger.Info("profiling '$Label' with Profiler $script:PinnedVersion"); $Logger.Increment('profiler.runs') }
    $output = Trace-Script -ScriptBlock $ScriptBlock -DisableWarning 6>$null
    $trace = @($output | Where-Object { $_.GetType().FullName -eq 'Profiler.Trace' }) | Select-Object -Last 1
    if ($null -eq $trace) { if ($Logger) { $Logger.Increment('profiler.failed') }; throw 'RunProfilerNoTrace' }
    $report = [ordered]@{
        Label          = $Label
        ProfilerVersion = $script:PinnedVersion
        PowerShell     = $PSVersionTable.PSVersion.ToString()
        TotalMs        = [Math]::Round(([TimeSpan]$trace.TotalDuration).TotalMilliseconds, 3)
        TopLinesBySelfDuration     = @(Convert-RunTraceRows $trace.Top50SelfDuration)
        TopFunctionsBySelfDuration = @(Convert-RunTraceRows $trace.Top50FunctionSelfDuration)
    }
    [void][IO.Directory]::CreateDirectory($OutputDirectory)
    $path = [IO.Path]::Combine(([IO.Path]::GetFullPath($OutputDirectory)),"$Label.profile.json")
    # The report contains two arrays of flat records. The default JSON depth includes their scalar fields.
    Write-RunTextFile -Path $path -Text ((ConvertTo-Json -InputObject $report) + "`n")
    if ($Logger) { $Logger.Increment('profiler.exported'); $Logger.Info("profile written to $path") }
    return $path
}

function Invoke-QuietProfiledTestCommand {
    <#
    .SYNOPSIS
    Profiles a bound test command and returns its output and report.
    .PARAMETER TestCommand
    Test invocation with its caller state.
    .PARAMETER WorkspaceRoot
    Checkout owning the profiler tools cache.
    .PARAMETER RunDirectory
    Report directory of the test worker.
    .PARAMETER Suite
    Selected suite and profile report label.
    #>
    param([scriptblock]$TestCommand,[string]$WorkspaceRoot,[string]$RunDirectory,[string]$Suite)
    $tools=& $script:ProfilerInitializer -OutputDirectory ([IO.Path]::Combine($WorkspaceRoot,'.cache','profilers')) -Module profiler -Confirm:$false
    $captured=[Collections.Generic.List[object]]::new()
    $boundTest=$TestCommand
    $invoke={foreach($item in (& $boundTest)){$captured.Add($item)}}.GetNewClosure()
    $caseWorkerBefore=$env:QUIETLY_TEST_CASE_WORKER
    try{
        # Keep PowerShell assertions in the traced process where the runner supports it.
        $env:QUIETLY_TEST_CASE_WORKER='1'
        $trace=Invoke-RunProfiled -ScriptBlock $invoke -OutputDirectory ([IO.Path]::Combine($RunDirectory,'profiling')) -Label $Suite -ProfilerModulePath $tools.ProfilerModulePath
        if(![IO.File]::Exists($trace)){throw 'CompanionProfilingReportMissing'}
        [pscustomobject]@{Output=$captured.ToArray();Profiling=[pscustomobject]@{State='Success';Companion=$Suite;Report=$trace}}
    }finally{$env:QUIETLY_TEST_CASE_WORKER=$caseWorkerBefore}
}

Export-ModuleMember -Function Resolve-RunProfilerModule, Invoke-RunProfiled, Invoke-QuietProfiledTestCommand
