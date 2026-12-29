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
Import-Module ([IO.Path]::Combine($PSScriptRoot,'SourceIdentity.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ContainerConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ContainerScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsImpact.psm1')) -DisableNameChecking -ErrorAction Stop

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
        $summary=Invoke-QuietScriptsSupervisedWorker -ModulePath ([IO.Path]::Combine($PSScriptRoot,'Invoke-ScriptsTests.psm1')) -WorkerFunction $worker -RequestPath $requestPath -RunDirectory $RunDirectory -WorkspaceRoot $WorkspaceRoot -Headless:$Headless -TimeoutSeconds $TimeoutSeconds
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

function Resolve-QuietScriptsTestLocation {
    <#
    .SYNOPSIS
    Decides where a scripts test run executes, on this host or in a container: {Engine, Image, Pull, Reason}.
    .DESCRIPTION
    Location 'host' runs here. 'container' requires the configured runtime and fails without it (ScriptsTestContainerUnavailable),
    pulling a missing image. 'auto' runs in a container only for an interactive run, when a runtime is found and the
    image is already local; a -Headless (CI) run stays on its host, which its workflow chose. A run selected by name or
    tag, or against another scripts root (a mutant copy), stays on the host: the container runs the checkout's own
    scripts and selects by path only. Engine is null for the host, and Reason says why.
    .PARAMETER Configuration
    Result of Get-QuietContainerConfiguration.
    .PARAMETER Location
    Explicit location, which overrides the configuration; empty uses it.
    .PARAMETER WorkspaceRoot
    Checkout root.
    .PARAMETER Headless
    The run is a CI run without monitor.
    .PARAMETER HostOnly
    Why this run cannot leave the host (a name or tag selection, another scripts root); empty when it can.
    #>
    param([Parameter(Mandatory)]$Configuration,[AllowEmptyString()][ValidateSet('','auto','host','container')][string]$Location='',[Parameter(Mandatory)][string]$WorkspaceRoot,[switch]$Headless,[AllowEmptyString()][string]$HostOnly='') $wanted=if($Location){$Location.ToLowerInvariant()}else{[string]$Configuration.ScriptsTestsLocation}
    $onHost={param([string]$Reason)[pscustomobject]@{Engine=$null;Image=$null;Pull=$false;Reason=$Reason}}
    # The location is lowercased above, and the configuration takes only lowercase auto, host or container.
    # PSMutant-Equivalent: -ceq -> -eq: the wanted location is lowercase.
    if($wanted -ceq 'host'){return & $onHost 'location: host'}
    # PSMutant-Equivalent: -ceq -> -eq: the wanted location is lowercase.
    $container=$wanted -ceq 'container'
    if($HostOnly){
        if($container){throw ('ScriptsTestContainerUnsupported: '+$HostOnly)}
        return & $onHost $HostOnly
    }
    # PSMutant-Equivalent: -ceq -> -eq: the wanted location is lowercase.
    if($wanted -ceq 'auto' -and $Headless){return & $onHost 'a -Headless run stays on its host'}
    $runtime=Resolve-QuietContainerRuntime -Runtime $Configuration.Runtime -WorkspaceRoot $WorkspaceRoot
    $image=if($Configuration.ScriptsTestsImage){[string]$Configuration.ScriptsTestsImage}else{Get-QuietContainerScriptsTestsImage -WorkspaceRoot $WorkspaceRoot}
    if(!$runtime.Engine){
        if($container){throw ('ScriptsTestContainerUnavailable: '+$runtime.Reason)}
        return & $onHost $runtime.Reason
    }
    if($container){return [pscustomobject]@{Engine=$runtime.Engine;Image=$image;Pull=$true;Reason=$null}}
    # auto never downloads an image: a run that would wait for a pull stays on the host.
    $found=Invoke-QuietContainerScriptsTestsProcess -FilePath $runtime.Engine -Arguments @('image','inspect','--format','{{.Id}}',$image) -WorkingDirectory $WorkspaceRoot -TimeoutSeconds 30
    if($found.Outcome -ne 'Success'){return & $onHost ('image not local: '+$image)}
    [pscustomobject]@{Engine=$runtime.Engine;Image=$image;Pull=$false;Reason=$null}
}

function Get-QuietScriptsTestSkippedSelection {
    <#
    .SYNOPSIS
    Lists the tests a container run skipped, as the host selection that runs them again: {Path, FullNameFilter}.
    .DESCRIPTION
    Reads the guest report.json; each test whose Result is Skipped gives its file, relative to test/scripts, and its
    full name with the wildcard characters escaped, since Pester matches full-name filters as wildcards. A missing or
    unreadable report selects nothing.
    .PARAMETER ReportPath
    Host copy of the guest report.json.
    #>
    param([Parameter(Mandatory)][string]$ReportPath)
    $report=try{Get-Content -LiteralPath $ReportPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable}catch{$null}
    $files=[Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    $names=[Collections.Generic.List[string]]::new()
    foreach($case in @(if($report -is [Collections.IDictionary]){$report['Cases']})){
        if($case -isnot [Collections.IDictionary] -or [string]$case['Result'] -cne 'Skipped'){continue}
        $file=[string]$case['File'];$marker='/test/scripts/'
        $at=$file.Replace('\','/').LastIndexOf($marker,[StringComparison]::Ordinal)
        if($at -lt 0 -or [string]::IsNullOrEmpty([string]$case['Name'])){continue}
        [void]$files.Add($file.Replace('\','/').Substring($at+$marker.Length))
        $names.Add([Management.Automation.WildcardPattern]::Escape([string]$case['Name']))
    }
    [pscustomobject]@{Path=[string[]]@($files);FullNameFilter=[string[]]$names.ToArray()}
}

function Invoke-QuietScriptsTestsInContainer {
    <#
    .SYNOPSIS
    Runs a scripts test selection in a container, then, on Windows, the tests it skipped on this host; returns the outcome.
    .DESCRIPTION
    Invoke-QuietContainerScriptsTests runs the selection on a snapshot of the checkout in the container, whose guest run
    stays inside it (-Location host). Tests written for Windows skip there, so on a Windows host the tests the guest
    skipped run again here through Invoke-QuietScriptInvokeScriptsTests, without coverage, in <run>/host. The outcome
    has the shape of Invoke-QuietScriptInvokeScriptsTests plus Location, Container (the guest's counts) and Host (the
    host run, or null): the run succeeds only when both do, and the counts add up both runs. The container restores
    the resources and builds the engine only when Quietly is 'on' or a selected test declares
    '#ScriptsImpact: RequiresBuild' (Test-QuietScriptsTestsRequireBuild); otherwise its guest run starts its workers
    directly.
    .PARAMETER WorkspaceRoot
    Checkout root.
    .PARAMETER TestsRoot
    Tests root, for the host run.
    .PARAMETER ScriptsRoot
    Scripts root, for the host run.
    .PARAMETER Placement
    Result of Resolve-QuietScriptsTestLocation with an engine.
    .PARAMETER Kind
    Unit, Integration or All.
    .PARAMETER Path
    Test files or directories relative to the tests root.
    .PARAMETER Seed
    Seed; 0 lets the guest generate one, which the host run then reuses.
    .PARAMETER CoveragePlan
    Optional CI plan of previously measured coverage groups. Requires a coverage run.
    .PARAMETER Coverage
    Measures coverage in the container only.
    .PARAMETER Headless
    No monitor for the container run or the host run.
    .PARAMETER RunDirectory
    New run directory; defaults under the container-scripts-tests report root.
    .PARAMETER TimeoutSeconds
    Deadline of each run, at most 6600 s in the container.
    .PARAMETER Offline
    Requires the host's pinned test tools to be cached already.
    .PARAMETER ThrottleLimit
    Worker processes of the host run.
    .PARAMETER NoDefenderExclusion
    Keeps Defender scanning the host run's temporary directory.
    .PARAMETER AllowElevationPrompt
    Lets an unelevated host run ask for administrator rights, through one Windows elevation prompt, for that exclusion.
    .PARAMETER Quietly
    Quietly runner setting of the host run.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$TestsRoot,[Parameter(Mandatory)][string]$ScriptsRoot,[Parameter(Mandatory)]$Placement,[ValidateSet('Unit','Integration','All')][string]$Kind='All',[string[]]$Path=@(),[int]$Seed,[string]$CoveragePlan,[switch]$Coverage,[switch]$Headless,[string]$RunDirectory,[int]$TimeoutSeconds=1800,[switch]$Offline,[ValidateRange(0,64)][int]$ThrottleLimit=0,[switch]$NoDefenderExclusion,[switch]$AllowElevationPrompt,[ValidateSet('auto','on','off',IgnoreCase=$false)][string]$Quietly='auto') $relative=[string[]]@(Split-QuietScriptsTestPath $Path|ForEach-Object {$_.Replace('\','/').TrimEnd('/')})
    Write-Host ('Location: container ({0}, {1})' -f $Placement.Engine,$Placement.Image)
    # PSMutant-Equivalent: -ceq -> -eq: the parameter takes only lowercase auto, on or off.
    $build=$Quietly -ceq 'on' -or (Test-QuietScriptsTestsRequireBuild -TestsRoot $TestsRoot -Kind $Kind -Path $relative)
    if(!$build){Write-Host 'Build: skipped, no selected test requires the engine'}
    $guest=Invoke-QuietContainerScriptsTests -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -Image $Placement.Image -ContainerRuntime $Placement.Engine -Pull:$Placement.Pull -Kind $Kind -Path $relative -Seed $Seed -CoveragePlan $CoveragePlan -Coverage:$Coverage -SkipBuild:(!$build) -TimeoutSeconds ([Math]::Min($TimeoutSeconds,6600)) -ThrottleLimit $ThrottleLimit -Monitor:(!$Headless) -Confirm:$false
    $report=$guest.Report
    # A crashed guest has no report: ${report}?. reads $null where strict mode refuses a member of $null.
    $counts=@{Passed=[int]${report}?.Passed;Failed=[int]${report}?.Failed}
    $state=[string]$guest.State
    # A guest without report has no counts to print, only why.
    $why=if($guest.Error){' ('+$guest.Error+')'}
    Write-Host $(if($null -eq ${report}?.Passed){'Container: {0}{1}' -f $state,$why}else{'Container: {0}, {1} passed, {2} failed, {3} skipped{4}' -f $state,$report.Passed,$report.Failed,$report.Skipped,$why})
    # The guest named its failures.log by its guest path; the copied run directory holds it on this host.
    $failuresLog=[IO.Path]::Combine($guest.RunDirectory,'guest','failures.log')
    if([IO.File]::Exists($failuresLog)){Write-Host ('Container failure details: '+$failuresLog)}
    $hostRun=$null
    $selection=Get-QuietScriptsTestSkippedSelection -ReportPath ([IO.Path]::Combine($guest.RunDirectory,'guest','report.json'))
    if((Test-QuietScriptsTestsWindowsHost) -and $selection.FullNameFilter.Count){
        Write-Host ('Host: {0} test(s) the container skipped run on this Windows host' -f $selection.FullNameFilter.Count)
        $hostSeed=if(${report}?.Seed){[int]$report.Seed}else{$Seed}
        $hostRun=Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $WorkspaceRoot -TestsRoot $TestsRoot -ScriptsRoot $ScriptsRoot -Kind $Kind -Path $selection.Path -FullNameFilter $selection.FullNameFilter -Seed $hostSeed -Headless:$Headless -RunDirectory ([IO.Path]::Combine($guest.RunDirectory,'host')) -TimeoutSeconds $TimeoutSeconds -Offline:$Offline -ThrottleLimit $ThrottleLimit -NoDefenderExclusion:$NoDefenderExclusion -AllowElevationPrompt:$AllowElevationPrompt -Quietly $Quietly
        $counts.Passed+=$hostRun.Passed;$counts.Failed+=$hostRun.Failed
        # The host run decides only when the container run succeeded: its failure is the first to report.
        if($state -ceq 'Success'){$state=$hostRun.State}
    }
    [pscustomobject][ordered]@{
        State=$state;Passed=$counts.Passed;Failed=$counts.Failed;Partial=[bool]($relative.Count -or [bool]${report}?.Partial);Seed=${report}?.Seed
        RunDirectory=$guest.RunDirectory;Report=[IO.Path]::Combine($guest.RunDirectory,'guest','report.json');Incomplete=($null -eq ${report}?.Passed -or ($null -ne $hostRun -and [bool]$hostRun.Incomplete));ExitCode=(Get-QuietScriptsTestExitCode $state)
        Location='Container';Container=$report;Host=$hostRun
    }
}

function Invoke-QuietScriptsTestWorker {
    <#
    .SYNOPSIS
    Worker body: imports the pinned Pester, runs the planned files once and saves report, status and summary.
    .PARAMETER RequestPath
    request.json written by Invoke-QuietScriptInvokeScriptsTests.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $PSStyle.OutputRendering='PlainText'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    $runDirectory=$request.RunDirectory
    $statusPath=[IO.Path]::Combine($runDirectory,'status.json');$summaryPath=[IO.Path]::Combine($runDirectory,'summary.json')
    $status=New-QuietScriptsTestStatus -WorkspaceRoot $request.WorkspaceRoot -Plan $request.Plan -ProcessId $PID
    Write-WorkspaceJson $statusPath $status
    try{
        Set-QuietScriptsTestTemporaryDirectory -Request $request
        $env:QUIETLY_TEST_SEED=[string]$request.Seed
        $env:QUIETLY_SCRIPTS_ROOT=$request.ScriptsRoot
        $env:QUIETLY_WORKSPACE_ROOT=$request.WorkspaceRoot
        # Global: the test files run outside this module (see below) and must resolve Describe/It to the
        # pinned Pester; otherwise PowerShell autoloads another Pester from PSModulePath, which starts its own run.
        Import-Module $request.PesterModulePath -Force -Global -DisableNameChecking -ErrorAction Stop
        $loaded=@(Get-Module Pester -All)
        if($loaded.Count -ne 1 -or $loaded.Version -ne [version]'6.3.0'){throw 'ScriptsTestPesterVersionMismatch'}
        Write-Host ("Seed: $($request.Seed) (replay with -Seed $($request.Seed))")
        $configuration=New-PesterConfiguration -Hashtable $request.Configuration
        # The JUnit report is written below, once its texts are XML-safe: Pester's own export fails the whole run on
        # a control character, such as the ANSI colors of an error captured from a child process.
        $junitPath=if($configuration.TestResult.Enabled.Value){$configuration.TestResult.OutputPath.Value}
        $configuration.TestResult.Enabled=$false
        # Pester runs the test files in its caller's session state. Calling it from this module would let
        # the trusted libraries imported here shadow the ones the tests import from QUIETLY_SCRIPTS_ROOT,
        # so it is called from an empty dynamic module whose command lookup falls through to the global scope.
        $testScope=New-Module -Name QuietScriptsTestScope -ScriptBlock {}
        # A work item of a parallel run first announces how many tests it will run: the run shows the expected total.
        # Only a work item's request names Announce and CoverageCommands: strict mode refuses a member read of an absent key.
        if($request['Announce']){Write-Host ('Tests expected: {0}' -f (Measure-QuietScriptsTestCount -Configuration $request.Configuration -Scope $testScope))}
        $result=& $testScope { param($InvokePester,$Configuration) & $InvokePester -Configuration $Configuration } (Get-Command Invoke-Pester) $configuration
        if($null -ne $junitPath -and $null -ne $result){
            $null=Protect-QuietScriptsTestResult -Result $result
            Export-JUnitReport -Result $result -Path $junitPath
        }
        # A coverage group: the run merges these commands with those of the other groups, then applies the threshold.
        if($request['CoverageCommands']){Write-WorkspaceJson ([IO.Path]::Combine($runDirectory,'coverage.commands.json')) (ConvertTo-QuietScriptsCoverageCommands -Result $result -ScriptsRoot $request.ScriptsRoot)}
        # A measured single process computes its percentage from the same command lists as merged groups.
        $commands=if($null -ne $request['CoverageTarget']){ConvertTo-QuietScriptsCoverageCommands -Result $result -ScriptsRoot $request.ScriptsRoot}
        $report=ConvertTo-QuietScriptsTestReport -Result $result -Plan $request.Plan -Seed ([int]$request.Seed) -CoverageTarget $request['CoverageTarget'] -CoverageCommands $commands
        Write-WorkspaceJson ([IO.Path]::Combine($runDirectory,'report.json')) $report
        # The supervised worker's live output is the primary CI log. Emit structured failure details here:
        # the report is complete at this point, and Pester's detailed output is not reliably forwarded by
        # the worker monitor on every host.
        Write-QuietScriptsTestFailures -Report $report -RunDirectory $runDirectory
        $status=Update-QuietScriptsTestStatus -Status $status -Report $report
    }catch{
        Write-Host ('Worker error: '+$_.Exception.Message)
        $status=Update-QuietScriptsTestStatus -Status $status -ErrorMessage $_.Exception.Message
    }
    Write-WorkspaceJson $statusPath $status
    Write-WorkspaceJson $summaryPath @{State=$status}
}

function Measure-QuietScriptsTestCount {
    <#
    .SYNOPSIS
    Discovers the tests a run configuration selects, without running them, and returns their count.
    .DESCRIPTION
    Runs Pester's discovery alone (Run.SkipRun), quiet and without coverage or result file, with the same paths and
    filters; a test counts when its filters select it, a skipped one included.
    .PARAMETER Configuration
    Pester configuration of the run, as a hashtable.
    .PARAMETER Scope
    Module whose session state runs the test files, as for the run itself.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Configuration,[Parameter(Mandatory)][psmoduleinfo]$Scope)
    $discovery=New-PesterConfiguration -Hashtable $Configuration
    $discovery.Run.SkipRun=$true;$discovery.Run.PassThru=$true;$discovery.Output.Verbosity='None'
    $discovery.CodeCoverage.Enabled=$false;$discovery.TestResult.Enabled=$false
    $result=& $Scope { param($InvokePester,$Configuration) & $InvokePester -Configuration $Configuration } (Get-Command Invoke-Pester) $discovery
    @($result.Tests|Where-Object ShouldRun).Count
}

function Invoke-QuietScriptsTestCountWorker {
    <#
    .SYNOPSIS
    Discovery worker of a parallel run: counts every test the run selects, across all its files, and saves expected.json.
    .DESCRIPTION
    Runs beside the work items, on the processor the run leaves free, with the same environment and Pester. The parallel
    worker publishes the count as the exact expected total once expected.json exists; until then the total adds up the
    items' own announcements. A failure leaves no expected.json, so the total stays partial.
    .PARAMETER RequestPath
    request.json written by Invoke-QuietScriptInvokeScriptsTests.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    Set-QuietScriptsTestTemporaryDirectory -Request $request
    $env:QUIETLY_TEST_SEED=[string]$request.Seed
    $env:QUIETLY_SCRIPTS_ROOT=$request.ScriptsRoot
    $env:QUIETLY_WORKSPACE_ROOT=$request.WorkspaceRoot
    Import-Module $request.PesterModulePath -Force -Global -DisableNameChecking -ErrorAction Stop
    $count=Measure-QuietScriptsTestCount -Configuration $request.Configuration -Scope (New-Module -Name QuietScriptsTestScope -ScriptBlock {})
    Write-WorkspaceJson ([IO.Path]::Combine($request.RunDirectory,'expected.json')) ([ordered]@{Count=$count})
}

function Resolve-QuietScriptsTestEngine {
    <#
    .SYNOPSIS
    Finds the Quietly Core engine of this checkout that a run can dogfood: {Manifest, Reason}.
    .DESCRIPTION
    Manifest is the Core module manifest when every output its BuildProjects declare passes Test-QuietBuildManifest,
    that is, built from the current sources. Otherwise Manifest is null and Reason says why: a missing, stale or modified
    build never fails the run, it only runs without the engine.
    .PARAMETER WorkspaceRoot
    Repository root.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    $relative='src/Core/src/Quietly'
    # Full path: the separators of the relative path become the platform's, for the printed runner line.
    $manifest=[IO.Path]::GetFullPath([IO.Path]::Combine($WorkspaceRoot,$relative,'Quietly.psd1'))
    try{
        if(![IO.File]::Exists($manifest)){throw 'CoreManifestMissing'}
        $data=Import-PowerShellDataFile -LiteralPath $manifest
        foreach($project in @($data.PrivateData.Quietly.BuildProjects)){
            foreach($output in @($project.Outputs.Values)){$null=Test-QuietBuildManifest $WorkspaceRoot ($relative+'/'+$output)}
        }
        [pscustomobject]@{Manifest=$manifest;Reason=$null}
    }catch{[pscustomobject]@{Manifest=$null;Reason=$_.Exception.Message}}
}

function Invoke-QuietScriptsTestQuietLauncher {
    <#
    .SYNOPSIS
    Launcher of one work item: runs its Pester worker with Invoke-Quietly and relays the tests it parses.
    .DESCRIPTION
    Imports the Core engine the request names, then runs Invoke-QuietScriptsTestWorker in a child pwsh through
    Invoke-Quietly. The -Output callback receives the child's output line by line: a standard output line goes through
    Add-QuietScriptsTestLiveLine on a relay state, and only what it returns reaches this process's standard output, one
    '[<mark>][<blocks> > <test>]' line per test and the 'Tests expected: <n>' announcement; a standard error line goes
    to this process's standard error. The child saves the item's report and status as it does without a launcher.
    When the engine cannot run the child, or its outcome is not Success, the reason goes to standard error, and to
    status.json when the child saved neither a report nor an error of its own.
    .PARAMETER RequestPath
    The item's request.json (New-QuietScriptsTestShardRequest), naming EngineManifest and TimeoutSeconds.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    $problem=$null
    try{
        Import-Module $request.EngineManifest -Global -DisableNameChecking -ErrorAction Stop
        $command=Get-QuietScriptsWorkerCommand -ModulePath ([IO.Path]::Combine($PSScriptRoot,'Invoke-ScriptsTests.psm1')) -WorkerFunction 'Invoke-QuietScriptsTestWorker' -RequestPath $RequestPath
        # The run's own limit: the engine never stops an item that the run still waits for.
        $result=Invoke-Quietly -Mode Script -AsObject -Context 'scripts-tests' -WorkingDirectory $request.WorkspaceRoot -TimeoutSeconds ([int]$request.TimeoutSeconds) -RecordDelimiter "`n" -MaxRecordBytes 1048576 -Data @{State=(New-QuietScriptsTestRelayState)} -Output {
            param($record,$runtime)
            $line=([string]$record.Text).TrimEnd("`r","`n")
            # PSMutant-Equivalent: -cne -> -ne: the engine names a record's stream stdout, stderr or terminal, in lowercase only.
            if([string]$record.Stream -cne 'stdout'){[Console]::Error.WriteLine($line);return}
            $found=Add-QuietScriptsTestLiveLine -State $runtime.Data.State -Line $line
            if($null -ne $found){[Console]::Out.WriteLine($found)}
        } -Complete {
            param($runtime)
            $state=$runtime.Data.State
            [pscustomobject]@{Passed=$state.Passed;Failed=$state.Failed;Skipped=$state.Skipped;Inconclusive=$state.Inconclusive}
        } -FilePath $command.FilePath -ArgumentList $command.ArgumentList
        if([string]$result.Outcome -cne 'Success'){$problem='Invoke-Quietly outcome: '+$result.Outcome}
    }catch{$problem='Quietly launcher: '+$_.Exception.Message}
    if($null -eq $problem){return}
    [Console]::Error.WriteLine($problem)
    $statusPath=[IO.Path]::Combine($request.RunDirectory,'status.json')
    $saved=try{(Get-Content -LiteralPath $statusPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable)['Error']}catch{$null}
    if(![IO.File]::Exists([IO.Path]::Combine($request.RunDirectory,'report.json')) -and [string]::IsNullOrWhiteSpace([string]$saved)){Write-WorkspaceJson $statusPath ([ordered]@{Error=$problem})}
}

function Set-QuietScriptsTestTemporaryDirectory {
    <#
    .SYNOPSIS
    Points this worker process's temporary directory (TEMP, TMP, TMPDIR) at the run's own, when the request names one.
    .PARAMETER Request
    Run request (request.json read as a hashtable).
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Request)
    if(!$Request.Contains('TempDirectory') -or [string]::IsNullOrWhiteSpace([string]$Request['TempDirectory'])){return}
    $directory=[string]$Request['TempDirectory']
    [void][IO.Directory]::CreateDirectory($directory)
    $env:TEMP=$directory;$env:TMP=$directory;$env:TMPDIR=$directory
}

function Write-QuietScriptsTestFailures {
    <#
    .SYNOPSIS
    Prints the name, file and message of each failure of a saved report, and saves them with their stack traces in failures.log.
    .DESCRIPTION
    The worker log is the primary CI log, and a stack trace would flood it: the console line points at failures.log, a
    UTF-8 text file in the run directory that keeps every detail.
    .PARAMETER Report
    Saved run report.
    .PARAMETER RunDirectory
    Run directory holding report.json.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Report,[Parameter(Mandatory)][string]$RunDirectory)
    if([int]$Report.Failed -le 0){return}
    Write-Host ("Failed test details ({0} failure(s)):" -f @($Report.Failures).Count)
    if(@($Report.Failures).Count -eq 0){
        Write-Host ("No per-test error records were available. Full report: {0}" -f ([IO.Path]::Combine($RunDirectory,'report.json')))
    }
    $details=[Collections.Generic.List[string]]::new()
    foreach($failure in @($Report.Failures)){
        $lines=[Collections.Generic.List[string]]::new()
        $lines.Add(("[FAILED] {0}" -f $failure.Name))
        if(![string]::IsNullOrWhiteSpace([string]$failure.File)){$lines.Add(("  File: {0}" -f $failure.File))}
        if(![string]::IsNullOrWhiteSpace([string]$failure.Message)){$lines.Add(("  Message: {0}" -f $failure.Message))}
        foreach($line in $lines){Write-Host $line;$details.Add($line)}
        if(![string]::IsNullOrWhiteSpace([string]$failure.StackTrace)){$details.Add('  Stack trace:');$details.Add(([string]$failure.StackTrace).Replace("`r`n","`n").TrimEnd("`n"))}
    }
    if($details.Count){
        $path=[IO.Path]::Combine($RunDirectory,'failures.log')
        [void][IO.Directory]::CreateDirectory($RunDirectory)
        [IO.File]::WriteAllText($path,(($details -join "`n")+"`n"),[Text.UTF8Encoding]::new($false))
        Write-Host ("Failure details: {0}" -f $path)
    }
}

function Write-QuietScriptsTestFailureSummary {
    <#
    .SYNOPSIS
    Prints the failures of a saved report, at most Limit of them with the first line of each message, then where failures.log is.
    .DESCRIPTION
    The supervisor forwards only the last lines of a burst of worker output, so the list the worker printed can reach
    the console cut to its last failure. The launcher prints this bounded list from report.json once its worker has
    ended; failures.log keeps every failure with its whole message and stack trace.
    .PARAMETER Report
    report.json read back, or $null when the worker saved none.
    .PARAMETER FailuresLog
    Path of the run's failures.log.
    .PARAMETER Limit
    Most failures printed.
    #>
    param($Report,[Parameter(Mandatory)][string]$FailuresLog,[ValidateRange(1,1000)][int]$Limit=20) $field={param($Value,[string]$Name)
        # A report read back names only the fields its worker wrote: strict mode refuses an absent member.
        if($Value -is [Collections.IDictionary]){$Value[$Name]}elseif($null -ne $Value){$Value.PSObject.Properties[$Name]?.Value}}
    $failures=@(& $field $Report 'Failures'|Where-Object {$null -ne $_})
    if(!$failures.Count){return}
    Write-Host ('Failures ({0}):' -f $failures.Count)
    foreach($failure in ($failures|Select-Object -First $Limit)){
        $file=[string](& $field $failure 'File')
        Write-Host ('[FAILED] {0}{1}' -f (& $field $failure 'Name'),$(if(![string]::IsNullOrWhiteSpace($file)){' ('+[IO.Path]::GetFileName($file)+')'}))
        $message=(([string](& $field $failure 'Message')) -split '\r?\n')[0].Trim()
        if($message.Length -gt 200){$message=$message.Substring(0,200)+'…'}
        if($message){Write-Host ('  '+$message)}
    }
    if($failures.Count -gt $Limit){Write-Host ('… and {0} more' -f ($failures.Count-$Limit))}
    Write-Host ('Failure details: '+$FailuresLog)
}

function Invoke-QuietScriptsParallelTestWorker {
    <#
    .SYNOPSIS
    Worker body of a parallel run: runs each planned file in its own worker process, longest first, then merges their results.
    .DESCRIPTION
    Earlier runs beside this one record per-file durations (durations.json) that order the files. Prints one progress
    line per finished file and keeps status.json current, then saves the merged report, JUnit, durations, status and
    summary in the run directory. Each file's own logs stay under shards/.
    A coverage run starts one worker per group of files instead (Get-QuietScriptsCoverageGroups), merges the commands
    each group executed and applies the threshold to the whole; it prints the coverage and records no duration, since a
    group times its files together. It deals one group per worker, and at least eight with a coverage plan, so that a
    later run reuses the groups that no change reaches.
    .PARAMETER RequestPath
    request.json written by Invoke-QuietScriptInvokeScriptsTests.
    #>
    param([Parameter(Mandatory)][string]$RequestPath)
    $ErrorActionPreference='Stop'
    $PSStyle.OutputRendering='PlainText'
    $request=Get-Content -LiteralPath $RequestPath -Raw -Encoding utf8|ConvertFrom-Json -AsHashtable
    $runDirectory=$request.RunDirectory
    $statusPath=[IO.Path]::Combine($runDirectory,'status.json');$summaryPath=[IO.Path]::Combine($runDirectory,'summary.json')
    $status=New-QuietScriptsTestStatus -WorkspaceRoot $request.WorkspaceRoot -Plan $request.Plan -ProcessId $PID
    Write-WorkspaceJson $statusPath $status
    # Set before any step can fail: the cleanup below reads it, and strict mode refuses an unset variable.
    $discovery=@{}
    try{
        # Inherited by every file's worker process.
        Set-QuietScriptsTestTemporaryDirectory -Request $request
        $plan=$request.Plan
        $files=[string[]]@($plan.Files)
        $sizes=@{};foreach($file in $files){$sizes[$file]=[IO.FileInfo]::new($file).Length}
        $history=Read-QuietScriptsTestDurations -ReportRoot ([IO.Path]::GetDirectoryName($runDirectory))
        $measured=$null -ne $request.CoverageTarget
        if($measured){
            # A run with a coverage plan deals at least eight groups, whatever its workers: the next run then measures
            # again only the groups that a change reaches. Each process pays the fixed cost of a coverage once more:
            # 66 s on Ubuntu, 91 s on Windows and 98 s on Alpine in hosted run 52214614579, whose three workers ran
            # three groups. Eight groups there would add about two to three minutes to a run that reuses nothing:
            # an estimate, no run measured it yet.
            $count=if($request['CoveragePlan']){[Math]::Max(8,$request.Workers)}else{$request.Workers}
            $items=Get-QuietScriptsCoverageGroups -Files $files -TestsRoot $plan.TestsRoot -Durations $history -Sizes $sizes -Workers $count
        }else{
            $bodies=@{};foreach($file in $files){$bodies[$file]=Get-QuietScriptsTestLines -Path $file}
            # Name and tag filters exclude tests by themselves, which would hide a part's missing tests: such runs keep files whole.
            $filtered=@(@($plan.FullNameFilter)+@($plan.Tag)+@($plan.ExcludeTag)|Where-Object {![string]::IsNullOrWhiteSpace($_)}).Count -gt 0
            $items=Get-QuietScriptsTestShardPlan -Files $files -TestsRoot $plan.TestsRoot -Durations $history -Sizes $sizes -TestLines $bodies -Workers $request.Workers -NoSplit:$filtered
        }
        Write-Host ("Seed: $($request.Seed) (replay with -Seed $($request.Seed))")
        Write-Host ("Parallel: {0} test file(s) as {1} {2} on {3} worker process(es), longest first" -f $files.Count,$items.Count,$(if($measured){'coverage group(s)'}else{'work item(s)'}),$request.Workers)
        $tally=@{Passed=0;Failed=0;Skipped=0;Finished=0}
        # Live state of each started item, by directory: the tests it reported so far and the count it announced.
        $live=@{}
        # One discovery of every file runs beside the items and gives the exact total early; the items' own
        # announcements stand in until it ends, and for good when it fails.
        # The clock covers the discovery's whole wall time, its process start included, until the run reads its count.
        $discovery=@{Count=$null;Path=[IO.Path]::Combine($runDirectory,'expected.json');Clock=[Diagnostics.Stopwatch]::StartNew()}
        Write-Host '[info] Computing # tests...'
        $discovery.Process=Start-QuietScriptsWorkerProcess -ModulePath ([IO.Path]::Combine($PSScriptRoot,'Invoke-ScriptsTests.psm1')) -WorkerFunction 'Invoke-QuietScriptsTestCountWorker' -RequestPath $RequestPath -StandardOutput ([IO.Path]::Combine($runDirectory,'discovery.stdout.log')) -StandardError ([IO.Path]::Combine($runDirectory,'discovery.stderr.log'))
        $publish={
            if($null -eq $discovery.Count -and [IO.File]::Exists($discovery.Path)){
                $discovery.Count=[int](Get-Content -LiteralPath $discovery.Path -Raw -Encoding utf8|ConvertFrom-Json).Count
                Write-Host ('[info] Found {0} tests ({1:0.0} s)' -f $discovery.Count,$discovery.Clock.Elapsed.TotalSeconds)
            }
            $passed=$tally.Passed;$failed=$tally.Failed;$skipped=$tally.Skipped;$expected=0;$known=$live.Count -eq $items.Count
            # A saved report has no inconclusive count: every item's live count stands for it, finished or not.
            $inconclusive=0
            foreach($state in $live.Values){
                $inconclusive+=$state.Inconclusive
                if(!$state.Finished){$passed+=$state.Passed;$failed+=$state.Failed;$skipped+=$state.Skipped}
                if($null -eq $state.Expected){$known=$false}else{$expected+=$state.Expected}
            }
            if($null -ne $discovery.Count){$expected=$discovery.Count;$known=$true}
            $status.Passed=$passed;$status.Failed=$failed;$status.Expected=$expected;$status.ExpectedPartial=!$known
            $status.Counters=[ordered]@{Passed=$passed;Failed=$failed;Skipped=$skipped;Inconclusive=$inconclusive;Items=('{0}/{1}' -f $tally.Finished,$items.Count)}
            $status.Case=('{0}/{1}{2} test(s) run; {3}/{4} work item(s) finished' -f ($passed+$failed+$skipped),$expected,$(if(!$known){'+'}),$tally.Finished,$items.Count)
            Write-WorkspaceJson $statusPath $status
        }
        # Every poll publishes the status, at most every 100 ms: a small atomic write.
        $tick={param([object[]]$Running)
            foreach($shard in $Running){
                if(!$live.ContainsKey($shard.Directory)){
                    $label=if($measured){'G{0}' -f ($shard.Index+1)}else{(ConvertTo-QuietScriptsTestKey -Path $shard.Item.File -TestsRoot $plan.TestsRoot)+$(if($shard.Item.Parts -gt 1){' {0}/{1}' -f $shard.Item.Part,$shard.Item.Parts})}
                    $live[$shard.Directory]=New-QuietScriptsTestLiveShard -Path ([IO.Path]::Combine($shard.Directory,'output.log')) -Label $label
                }
                foreach($line in @(Read-QuietScriptsTestLiveShard -State $live[$shard.Directory])){Write-Host $line}
            }
            & $publish
        }
        $progress={param($shard,$done,$total)
            $report=$shard.Report
            $name=(ConvertTo-QuietScriptsTestKey -Path $shard.File -TestsRoot $plan.TestsRoot)+$(if($shard.Item.Parts -gt 1){' part {0}/{1}' -f $shard.Item.Part,$shard.Item.Parts})+$(if($measured){' and {0} more file(s)' -f (@($shard.Item.Files).Count-1)})
            $line=if($report -is [Collections.IDictionary]){
                $tally.Passed+=[int]$report.Passed;$tally.Failed+=[int]$report.Failed;$tally.Skipped+=[int]$report.Skipped
                # The marks of the live lines: U+2713 passed, U+2717 failed, U+221E skipped.
                ('{0} {1}: {2} '+[char]0x2713+', {3} '+[char]0x2717+', {4} '+[char]0x221E) -f $report.State,$name,$report.Passed,$report.Failed,$report.Skipped
            }else{
                $tally.Failed++
                'Crash {0}: {1}' -f $name,$shard.Error
            }
            Write-Host ('[{0}/{1}] {2} ({3:0.0} s)' -f $done,$total,$line,$shard.Seconds)
            # The saved report replaces the item's live counts: it also counts failed blocks and containers.
            # OnTick has read every collected item before.
            $live[$shard.Directory].Finished=$true
            $tally.Finished=$done
            & $publish
        }
        # With the engine, each item's process is a launcher that runs the item's worker through Invoke-Quietly.
        $function=if([string]::IsNullOrWhiteSpace([string]$request['EngineManifest'])){'Invoke-QuietScriptsTestWorker'}else{'Invoke-QuietScriptsTestQuietLauncher'}
        $shards=Invoke-QuietScriptsTestShards -Request $request -Items $items -ThrottleLimit $request.Workers -ModulePath ([IO.Path]::Combine($PSScriptRoot,'Invoke-ScriptsTests.psm1')) -WorkerFunction $function -OnShard $progress -OnTick $tick
        $report=if($measured){Merge-QuietScriptsCoverageGroupReports -Plan $plan -Seed ([int]$request.Seed) -Groups $items -Shards $shards -CoverageTarget ([double]$request.CoverageTarget) -CoveragePlan $request['CoveragePlan']}
        else{Merge-QuietScriptsTestShardReports -Plan $plan -Seed ([int]$request.Seed) -Shards $shards}
        Write-WorkspaceJson ([IO.Path]::Combine($runDirectory,'report.json')) $report
        $byFile=@{};foreach($shard in $shards){if(!$byFile.ContainsKey($shard.File)){$byFile[$shard.File]=[Collections.Generic.List[object]]::new()};$byFile[$shard.File].Add($shard)}
        # Every planned file ran as at least one work item; a coverage group is listed under its first file, and its other files read nothing.
        # A file without an item of its own reads no entry, and Sort-Object drops the null it pipes.
        $junit=Merge-QuietScriptsJUnitDocuments -Shards @(foreach($file in $files){$byFile[$file]|Sort-Object {$_.Item.Part}})
        $junit.Save([string]$request.Configuration.TestResult.OutputPath)
        # A file's recorded duration is the worker time of all its parts, so the next run plans from the whole file.
        # A coverage group times its files together: it records none.
        if(!$measured){
            $durations=[Collections.Generic.List[object]]::new()
            # Measure-Object outputs nothing for a file without an item, so the sum is taken here; a loop over its absent entry runs no pass.
            foreach($file in $files){
                $seconds=0.0;foreach($shard in $byFile[$file]){$seconds+=[double]$shard.Seconds}
                $durations.Add([ordered]@{Path=(ConvertTo-QuietScriptsTestKey -Path $file -TestsRoot $plan.TestsRoot);Seconds=[Math]::Round($seconds,3)})
            }
            Write-WorkspaceJson ([IO.Path]::Combine($runDirectory,'durations.json')) ([ordered]@{Files=$durations.ToArray()})
        }
        Write-QuietScriptsTestFailures -Report $report -RunDirectory $runDirectory
        # Last and on one line: the monitor forwards only the latest lines of a burst.
        if($measured){Write-Host (Format-QuietScriptsCoverageSummary -Coverage $report['Coverage'])}
        $status=Update-QuietScriptsTestStatus -Status $status -Report $report
    }catch{
        Write-Host ('Worker error: '+$_.Exception.Message)
        $status=Update-QuietScriptsTestStatus -Status $status -ErrorMessage $_.Exception.Message
    }finally{
        # A discovery slower than the run itself has nothing left to tell. A run that fails before the discovery
        # starts has none: strict mode refuses a read of an absent key.
        $process=$discovery['Process']
        if($process -and !$process.HasExited){$process.Kill($true)}
    }
    Write-WorkspaceJson $statusPath $status
    Write-WorkspaceJson $summaryPath @{State=$status}
}

Export-ModuleMember -Function Split-QuietScriptsTestPath,Invoke-QuietScriptInvokeScriptsTests,Resolve-QuietScriptsTestLocation,Get-QuietScriptsTestSkippedSelection,Invoke-QuietScriptsTestsInContainer,Invoke-QuietScriptsTestWorker,Measure-QuietScriptsTestCount,Invoke-QuietScriptsTestCountWorker,Resolve-QuietScriptsTestEngine,Invoke-QuietScriptsTestQuietLauncher,Invoke-QuietScriptsParallelTestWorker
