#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ContainerConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ContainerScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'ScriptsImpact.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Invoke-ScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop

# A param() that holds a default or a validation shares its line with the first statement of the body. Pester counts no
# command on a param() line alone, so PSMutant would set every mutant of that line aside as not covered.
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

function Test-QuietScriptsTestLocationWindowsHost {
    <#
    .SYNOPSIS
    Tells whether this process runs on Windows (adapter replaced by test doubles).
    #>
    $IsWindows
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
    if((Test-QuietScriptsTestLocationWindowsHost) -and $selection.FullNameFilter.Count){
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

Export-ModuleMember -Function Resolve-QuietScriptsTestLocation,Get-QuietScriptsTestSkippedSelection,Invoke-QuietScriptsTestsInContainer
