#requires -Version 7.7
<#
.SYNOPSIS
Runs the Pester 6 unit and integration tests of ./scripts (test/scripts) in a supervised worker with a monitor.
.PARAMETER Kind
Unit, Integration or All (default).
.PARAMETER Path
Files or directories inside TestsRoot; the run becomes partial.
.PARAMETER FullNameFilter
Pester full-name filters; the run becomes partial.
.PARAMETER Tag
Pester tags to include; the run becomes partial.
.PARAMETER ExcludeTag
Pester tags to exclude; the run becomes partial.
.PARAMETER Seed
Seed exported as QUIETLY_TEST_SEED for property and fuzz tests; generated and recorded when omitted.
.PARAMETER CoveragePlan
Optional CI plan of previously measured coverage groups. Requires a coverage run.
.PARAMETER Coverage
Measures JaCoCo coverage of test/scripts/coverage.targets.psd1 and enforces its threshold.
.PARAMETER Headless
Disables the visible monitor (CI).
.PARAMETER RunDirectory
New run directory; defaults under the scripts-tests report root.
.PARAMETER TimeoutSeconds
Wall-clock limit for the worker (default 1800).
.PARAMETER WorkspaceRoot
Repository root; defaults to the parent of this scripts directory.
.PARAMETER TestsRoot
Tests root; defaults to <workspace>/test/scripts.
.PARAMETER ScriptsRoot
Scripts root exported as QUIETLY_SCRIPTS_ROOT (a mutated copy for mutation testing); defaults to this directory.
.PARAMETER Offline
Requires the pinned test tools to be cached already.
.PARAMETER ThrottleLimit
Worker processes run at once, one per test file; overrides scriptsTests.throttleLimit of .container.yaml and .container.local.yaml. 0, the default of both, uses every logical processor but two, at least one. A -Coverage run gives each worker a group of files and merges their coverage.
.PARAMETER NoDefenderExclusion
Keeps Microsoft Defender scanning the run's temporary directory. By default Windows excludes it until the run ends,
and removes it on success, failure or interruption, through an elevated guardian outside the run's process tree:
started directly in an elevated session, through one elevation prompt with -AllowElevationPrompt, and not at all in
any other unelevated run.
.PARAMETER AllowElevationPrompt
Lets an unelevated run ask for administrator rights, through one Windows elevation prompt, to exclude its temporary
directory from Microsoft Defender scanning. Without it a run never asks for elevation.
.PARAMETER Location
host, container or auto; overrides scriptsTests.location of .container.yaml and .container.local.yaml. In a
container, a snapshot of the checkout runs in the scriptsTests image; on Windows, the tests it skipped then run here.
.PARAMETER Quietly
auto, on or off, in lowercase as in scriptsTests.quietly, which it overrides: on fails without a current Core engine, off never uses Invoke-Quietly.
#>
[CmdletBinding(SupportsShouldProcess)]
param([ValidateSet('Unit','Integration','All')][string]$Kind='All',[string[]]$Path=@(),[string[]]$FullNameFilter=@(),[string[]]$Tag=@(),[string[]]$ExcludeTag=@(),[ValidateRange(0,2147483647)][int]$Seed=0,[string]$CoveragePlan,[switch]$Coverage,[switch]$Headless,[string]$RunDirectory,[ValidateRange(1,7200)][int]$TimeoutSeconds=1800,[string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..'))),[string]$TestsRoot,[string]$ScriptsRoot=$PSScriptRoot,[switch]$Offline,[ValidateRange(0,64)][int]$ThrottleLimit=0,[switch]$NoDefenderExclusion,[switch]$AllowElevationPrompt,[ValidateSet('','auto','host','container')][string]$Location='',[ValidateSet('','auto','on','off',IgnoreCase=$false)][string]$Quietly='')
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Invoke-ScriptsTests')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Invoke-ScriptsTests.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ScriptsTestLocation.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ContainerConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
# The worker's live lines carry Unicode marks; an OEM console code page would print them as look-alike letters.
Initialize-CiConsoleEncoding
if([string]::IsNullOrWhiteSpace($TestsRoot)){$TestsRoot=[IO.Path]::Combine($WorkspaceRoot,'test','scripts')}
# .container.yaml, then .container.local.yaml, then the explicit parameters decide where the tests run and how many files run at once.
$configuration=Get-QuietContainerConfiguration -WorkspaceRoot $WorkspaceRoot
if(!$Quietly){$Quietly=$configuration.ScriptsTestsQuietly}
# An explicit -ThrottleLimit wins, 0 included.
if(!$PSBoundParameters.ContainsKey('ThrottleLimit')){$ThrottleLimit=$configuration.ScriptsTestsThrottleLimit}
# The container runs the checkout's own scripts and selects by path only.
$hostOnly=if(@($FullNameFilter)+@($Tag)+@($ExcludeTag)|Where-Object {$_}){'a name or tag selection runs on the host'}elseif([IO.Path]::GetFullPath($ScriptsRoot).TrimEnd('\','/') -ne $PSScriptRoot.TrimEnd('\','/')){'another scripts root runs on the host'}else{''}
$placement=Resolve-QuietScriptsTestLocation -Configuration $configuration -Location $Location -WorkspaceRoot $WorkspaceRoot -Headless:$Headless -HostOnly $hostOnly
$outcome=if($placement.Engine){
    Invoke-QuietScriptsTestsInContainer -WorkspaceRoot $WorkspaceRoot -TestsRoot $TestsRoot -ScriptsRoot $ScriptsRoot -Placement $placement -Kind $Kind -Path $Path -Seed $Seed -CoveragePlan $CoveragePlan -Coverage:$Coverage -Headless:$Headless -RunDirectory $RunDirectory -TimeoutSeconds $TimeoutSeconds -Offline:$Offline -ThrottleLimit $ThrottleLimit -NoDefenderExclusion:$NoDefenderExclusion -AllowElevationPrompt:$AllowElevationPrompt -Quietly $Quietly
}else{
    Write-Host ('Location: host ({0})' -f $placement.Reason)
    Invoke-QuietScriptInvokeScriptsTests -WorkspaceRoot $WorkspaceRoot -TestsRoot $TestsRoot -ScriptsRoot $ScriptsRoot -Kind $Kind -Path $Path -FullNameFilter $FullNameFilter -Tag $Tag -ExcludeTag $ExcludeTag -Seed $Seed -CoveragePlan $CoveragePlan -Coverage:$Coverage -Headless:$Headless -RunDirectory $RunDirectory -TimeoutSeconds $TimeoutSeconds -Offline:$Offline -ThrottleLimit $ThrottleLimit -NoDefenderExclusion:$NoDefenderExclusion -AllowElevationPrompt:$AllowElevationPrompt -Quietly $Quietly
}
$outcome
if($outcome.ExitCode -ne 0){throw "Scripts tests $($outcome.State). See $($outcome.RunDirectory)"}
