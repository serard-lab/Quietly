#requires -Version 7.7
Set-StrictMode -Version Latest
#Objective: Runs the scripts Pester suites in a supervised worker with a monitor, pinned tools and saved reports.
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunToolCache.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'WorkspaceJson.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ReportPaths.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsWorker.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestShards.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Fix-WindowsDefender.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestEngine.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestFailures.psm1')) -DisableNameChecking -ErrorAction Stop

# A param() that holds a default or a validation shares its line with the first statement of the body. Pester counts no
# command on a param() line alone, so PSMutant would set every mutant of that line aside as not covered.
function Split-QuietScriptsTestPath {
    <#
    .SYNOPSIS
    Splits each test path on commas and drops blank entries, so that 'a,b' selects two paths.
    .DESCRIPTION
    pwsh -File binds '-Path a,b' as the single string 'a,b', where a PowerShell session binds two strings. Test file and
    directory names hold no comma, so both forms select the same files.
    .PARAMETER Path
    Test paths as given.
    #>
    param([AllowEmptyCollection()][string[]]$Path=@())
    [string[]]@($Path|ForEach-Object {$_.Split(',')}|ForEach-Object {$_.Trim()}|Where-Object {$_.Length})
}

function Test-QuietScriptsTestsWindowsHost {
    <#
    .SYNOPSIS
    Tells whether this process runs on Windows (adapter replaced by test doubles).
    #>
    $IsWindows
}

function Get-QuietScriptsTestRandom {
    <#
    .SYNOPSIS
    Returns the random source of a run's seed and directory name (adapter replaced by test doubles).
    #>
    [OutputType([Random])]
    param()
    [Random]::Shared
}

function Invoke-QuietScriptInvokeScriptsTests {
    <#
    .SYNOPSIS
    Plans, launches and supervises one scripts test run; returns its outcome and exit code.
    .PARAMETER WorkspaceRoot
    Repository root.
    .PARAMETER TestsRoot
    Tests root containing unit/ and integration/.
    .PARAMETER ScriptsRoot
    Scripts root exported as QUIETLY_SCRIPTS_ROOT; tests import libraries from it.
    .PARAMETER Kind
    Unit, Integration or All.
    .PARAMETER Path
    Optional file or directory selectors inside TestsRoot (partial run).
    .PARAMETER FullNameFilter
    Optional Pester full-name filters (partial run).
    .PARAMETER Tag
    Optional Pester tags (partial run).
    .PARAMETER ExcludeTag
    Optional excluded Pester tags (partial run).
    .PARAMETER Seed
    Seed exported as QUIETLY_TEST_SEED; generated when 0.
    .PARAMETER CoveragePlan
    Optional CI plan of previously measured coverage groups. Requires a coverage run.
    .PARAMETER Coverage
    Enables JaCoCo coverage on coverage.targets.psd1 and enforces its threshold.
    .PARAMETER Headless
    Disables the visible monitor (CI).
    .PARAMETER RunDirectory
    New run directory; an existing directory is rejected.
    .PARAMETER TimeoutSeconds
    Wall-clock limit for the worker.
    .PARAMETER Offline
    Requires the pinned test tools to be cached already.
    .PARAMETER ThrottleLimit
    Worker processes run at once, one per test file; 0 (default) uses every logical processor but two, at least one. A coverage run gives each worker a group of files and merges their coverage.
    .PARAMETER NoDefenderExclusion
    Keeps Defender scanning the run's temporary directory. Otherwise Windows excludes it until the run ends: directly in an
    elevated session, through one elevation prompt with AllowElevationPrompt, and not at all in any other unelevated run.
    The directory itself is deleted when the run ends, with or without the exclusion.
    .PARAMETER AllowElevationPrompt
    Lets an unelevated run ask for administrator rights, through one Windows elevation prompt, to exclude its temporary
    directory from Defender scanning. Without it a run never asks for elevation, with or without a monitor.
    .PARAMETER Quietly
    auto, or no value, runs each work item through Invoke-Quietly when this checkout's Core engine is built and current,
    and starts the workers directly otherwise; on requires that engine and fails before any effect without it; off
    always starts the workers directly. Only these lowercase values are accepted, as in scriptsTests.quietly: a
    case-insensitive 'ON' would otherwise pass validation and silently skip the engine requirement.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$TestsRoot,[Parameter(Mandatory)][string]$ScriptsRoot,[string]$Kind='All',[string[]]$Path=@(),[string[]]$FullNameFilter=@(),[string[]]$Tag=@(),[string[]]$ExcludeTag=@(),[int]$Seed,[string]$CoveragePlan,[switch]$Coverage,[switch]$Headless,[string]$RunDirectory,[int]$TimeoutSeconds=1800,[switch]$Offline,[ValidateRange(0,64)][int]$ThrottleLimit=0,[switch]$NoDefenderExclusion,[switch]$AllowElevationPrompt,[ValidateSet('auto','on','off',IgnoreCase=$false)][string]$Quietly) $WorkspaceRoot=[IO.Path]::GetFullPath($WorkspaceRoot);$ScriptsRoot=[IO.Path]::GetFullPath($ScriptsRoot)
    $Path=[string[]]@(Split-QuietScriptsTestPath $Path)
    if(![IO.Directory]::Exists($ScriptsRoot)){throw 'ScriptsTestPathInvalid: scripts-root'}
    # The run dogfoods Quietly when this checkout's engine is built and current; otherwise it starts its workers itself.
    # An explicit 'on' is never bypassed: a missing or stale engine fails the run before it starts.
    # PSMutant-Equivalent: -ceq -> -eq: the parameter takes only lowercase auto, on or off.
    $engine=if($Quietly -ceq 'off'){[pscustomobject]@{Manifest=$null;Reason='quietly: off'}}else{Resolve-QuietScriptsTestEngine -WorkspaceRoot $WorkspaceRoot}
    # PSMutant-Equivalent: -ceq -> -eq: the parameter takes only lowercase auto, on or off.
    if($Quietly -ceq 'on' -and !$engine.Manifest){throw ('ScriptsTestQuietlyUnavailable: '+$engine.Reason)}
    $plan=Get-QuietScriptsTestPlan -TestsRoot $TestsRoot -Kind $Kind -Path $Path -FullNameFilter $FullNameFilter -Tag $Tag -ExcludeTag $ExcludeTag
    $targets=if($Coverage){Get-QuietScriptsCoverageTargets -TestsRoot $plan.TestsRoot -ScriptsRoot $ScriptsRoot}
    $workers=Get-QuietScriptsTestWorkerCount -ThrottleLimit $ThrottleLimit -FileCount $plan.Files.Count
    $random=Get-QuietScriptsTestRandom
    if($Seed -eq 0){$Seed=$random.Next(1,[int]::MaxValue)}
    $windows=Test-QuietScriptsTestsWindowsHost
    if(!$Headless -and !$windows){throw 'Use the Windows host launcher for a visible local monitor; Headless is reserved for CI.'}
    $tools=Initialize-QuietTestTools -WorkspaceRoot $WorkspaceRoot -Tool pester -Offline:$Offline
    if([string]::IsNullOrWhiteSpace($RunDirectory)){$RunDirectory=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'scripts-tests'),([DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+('{0:x6}' -f $random.Next(0x1000000))))}
    # Against the PowerShell location, not the process directory: an editor terminal starts with a lower-case drive
    # letter there, and TestDrive would then differ in case from every path a test resolves from its location.
    $RunDirectory=[IO.Path]::GetFullPath($RunDirectory,$PWD.ProviderPath)
    if([IO.Directory]::Exists($RunDirectory) -or [IO.File]::Exists($RunDirectory)){throw 'TestRunDirectoryExists'}
    [void][IO.Directory]::CreateDirectory($RunDirectory)
    # Workers point TEMP here, so Pester's TestDrive and the files tests create stay inside the run.
    $temporary=[IO.Path]::Combine($RunDirectory,'tmp')
    [void][IO.Directory]::CreateDirectory($temporary)
    $request=[ordered]@{
        WorkspaceRoot=$WorkspaceRoot;ScriptsRoot=$ScriptsRoot;RunDirectory=$RunDirectory;Seed=$Seed;PesterModulePath=$tools.PesterModulePath
        Plan=$plan;CoverageTarget=${targets}?.Threshold;Workers=$workers;TempDirectory=$temporary;EngineManifest=$engine.Manifest;TimeoutSeconds=$TimeoutSeconds
        Configuration=(New-QuietScriptsPesterConfiguration -Plan $plan -RunDirectory $RunDirectory -CoverageTargets $targets)
    }
    if($CoveragePlan){
        if(!$Coverage -or $Kind -cne 'All' -or $Tag.Count -or $ExcludeTag.Count -or $FullNameFilter.Count){throw 'ScriptsCoveragePlanRequiresCoverage'}
        $request['CoveragePlan']=Get-Content -LiteralPath $CoveragePlan -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
        $catalogue=Get-QuietScriptsTestPlan -TestsRoot $TestsRoot
        $expected=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach($file in $catalogue.Files){[void]$expected.Add((ConvertTo-QuietScriptsTestKey -Path $file -TestsRoot $catalogue.TestsRoot))}
        if(!$expected.SetEquals([string[]]$request.CoveragePlan.Files) -or $request.CoveragePlan.Files.Count -ne $expected.Count){throw 'ScriptsCoverageInventoryChanged'}
    }
    $requestPath=[IO.Path]::Combine($RunDirectory,'request.json')
    Write-WorkspaceJson $requestPath $request
    Write-Host ("Scripts tests: kind=$Kind files=$($plan.Files.Count) workers=$workers seed=$Seed partial=$($plan.Partial) run=$RunDirectory")
    Write-Host $(if($engine.Manifest){'Runner: Invoke-Quietly ({0})' -f $engine.Manifest}else{'Runner: direct processes (Quietly engine unavailable: {0})' -f $engine.Reason})
    # Several workers: one process per test file, so no file shares state with another and each starts from a clean
    # session; under coverage, one process per group of files, merged by command.
    # Even one worker runs its items through the parallel worker: every run gets the live lines, the counts and the
    # discovered total.
    $worker='Invoke-QuietScriptsParallelTestWorker'
    $exclusion=$null
    if(!$NoDefenderExclusion -and $windows){ # coverage: windows-only
        # coverage: windows-only begin
        # A run asks for elevation only when told to: an unelevated run without the switch goes without the exclusion.
        $reason=if($AllowElevationPrompt){'needs Microsoft Defender and its PowerShell cmdlets'}else{'needs an elevated session, or -AllowElevationPrompt'}
        try{$exclusion=Enter-QuietDefenderTemporaryExclusion -Path $temporary -StaleRoot ([IO.Path]::GetDirectoryName($RunDirectory)) -AllowElevationPrompt:$AllowElevationPrompt -Confirm:$false}
        catch{$reason=$_.Exception.Message}
        Write-Host $(if($exclusion){"Defender exclusion: $temporary until the run ends (elevated guardian)"}else{"Defender exclusion: not applied ($reason)"})
        # coverage: windows-only end
    }
    # Whatever the outcome (success, failure, timeout, interruption), the temporary directory is deleted while still
    # excluded, then the exclusion is removed.
    try{
        $summary=Invoke-QuietScriptsSupervisedWorker -ModulePath ([IO.Path]::Combine($PSScriptRoot,'ScriptsTestWorkers.psm1')) -WorkerFunction $worker -RequestPath $requestPath -RunDirectory $RunDirectory -WorkspaceRoot $WorkspaceRoot -Headless:$Headless -TimeoutSeconds $TimeoutSeconds
    }finally{
        try{Remove-QuietScriptsTemporaryDirectory -Path $temporary}catch{Write-Host ('Temporary directory: removal failed ('+$_.Exception.Message+'); delete '+$temporary)} # coverage: windows-only
        if($exclusion){ # coverage: windows-only
            # coverage: windows-only begin
            try{Exit-QuietDefenderTemporaryExclusion -Exclusion $exclusion -Confirm:$false;Write-Host 'Defender exclusion: removed'}
            catch{Write-Host ('Defender exclusion: removal failed ('+$_.Exception.Message+'); the next run removes it')}
            # coverage: windows-only end
        }
    }
    $state=[string]$summary.State.State
    $reportPath=[IO.Path]::Combine($RunDirectory,'report.json')
    $report=if([IO.File]::Exists($reportPath)){Get-Content -LiteralPath $reportPath -Raw -Encoding utf8|ConvertFrom-Json}
    # The supervisor forwards only the last lines of a burst of worker output, so the launcher lists the failures itself.
    Write-QuietScriptsTestFailureSummary -Report $report -FailuresLog ([IO.Path]::Combine($RunDirectory,'failures.log'))
    # A synthesized terminal summary may carry no counters: strict mode refuses a read of an absent member.
    $counts=$summary.State
    [pscustomobject][ordered]@{
        State=$state;Passed=[int]$counts.PSObject.Properties['Passed']?.Value;Failed=[int]$counts.PSObject.Properties['Failed']?.Value;Partial=[bool]$plan.Partial;Seed=$Seed
        RunDirectory=$RunDirectory;Report=$reportPath;Incomplete=$(if($report){[bool]$report.Incomplete}else{$true});ExitCode=(Get-QuietScriptsTestExitCode $state)
    }
}

Export-ModuleMember -Function Split-QuietScriptsTestPath,Invoke-QuietScriptInvokeScriptsTests
