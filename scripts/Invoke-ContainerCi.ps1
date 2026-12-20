#requires -Version 7.7
<#
.SYNOPSIS
Runs existing prepared images; no pull, host installation or implicit dependency download.
.PARAMETER WorkspaceRoot
QuietCli2 root.
.PARAMETER Image
Prepared local image containing PowerShell, .NET 11 RC and Git.
.PARAMETER Platform
Platform label for the monitor.
.PARAMETER Headless
CI-only mode without a desktop window.
.PARAMETER TimeoutSeconds
Maximum worker duration, including staging and cleanup.
.PARAMETER ExpectedRuntimeIdentifier
Required guest RID; prevents a different architecture from being accepted as ARM qualification.
.PARAMETER Profiler
Enables a separate pinned PowerShell and CLR profiling pass, outside benchmark samples.
.PARAMETER ProfilerModulePath
Explicit Profiler 4.3.0 manifest; the launcher prepares a private cache when omitted.
.PARAMETER ClrProfilerPath
Explicit pinned dotnet-trace DLL.
.PARAMETER SkipTty
Excludes native TTY/PTY execution from this run; local runs include it by default.
.PARAMETER Suite
Companion scope, focused Import benchmark, or native C mutation campaign.
.PARAMETER Case
Development-only wildcard selecting Core cases; the guest report remains partial.
.PARAMETER ContainerRuntime
Explicit selection overrides the checkout dotenv key; absent configuration uses Podman-first application discovery on Windows and Linux.
#>
[CmdletBinding(SupportsShouldProcess)]param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[Parameter(Mandatory)][string]$Image,[ValidateSet('alpine','debian')][string]$Platform,[switch]$Headless,[ValidateRange(1,7200)][int]$TimeoutSeconds=900,[ValidatePattern('^linux-(musl-)?(x64|arm64)$')][string]$ExpectedRuntimeIdentifier,[switch]$SkipTty,[switch]$Profiler,[string]$ProfilerModulePath,[string]$ClrProfilerPath,[AllowEmptyString()][ValidateSet('','podman','docker')][string]$ContainerRuntime,[string]$Case)
dynamicparam {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
    $selectedRoot=if($PSBoundParameters.ContainsKey('WorkspaceRoot')){$PSBoundParameters['WorkspaceRoot']}else{Split-Path $PSScriptRoot -Parent}
    New-QuietWorkspaceSuiteParameter -WorkspaceRoot $selectedRoot -Scope Container
}
end {
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Invoke-ContainerCi')){return}
$Suite=if($PSBoundParameters.ContainsKey('Suite')){[string]$PSBoundParameters['Suite']}else{'All'}
if($Case -and $Suite -ne 'Core'){throw 'ContainerCaseRequiresCoreSuite'}
$ErrorActionPreference='Stop';Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
$ContainerRuntime=Resolve-QuietVirtEngine -ContainerRuntime $ContainerRuntime -WorkspaceRoot $WorkspaceRoot
if($Profiler){
    if($Suite -notin @('Core','All','Integration')){throw 'ProfilerRequiresCoreIntegration'}
    if(!$ProfilerModulePath -or !$ClrProfilerPath){
        $tools=& ([IO.Path]::Combine($PSScriptRoot,'Initialize-Profilers.ps1')) -OutputDirectory ([IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'profilers'),'pinned'))
        $ProfilerModulePath=$tools.ProfilerModulePath;$ClrProfilerPath=$tools.ClrProfilerPath
    }
}
$run=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'containers'),($Platform+'-'+[DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,6)))
[void][IO.Directory]::CreateDirectory($run)
$runner=(Get-Command pwsh -CommandType Application|Select-Object -First 1).Source
$arguments=@('-NoProfile','-File',(ConvertTo-CiArgument (([IO.Path]::Combine($PSScriptRoot,'Invoke-ContainerWorker.ps1')))),'-WorkspaceRoot',(ConvertTo-CiArgument ($WorkspaceRoot)),'-RunDirectory',(ConvertTo-CiArgument ($run)),'-Image',(ConvertTo-CiArgument ($Image)),'-Platform',$Platform)
if($ExpectedRuntimeIdentifier){$arguments+=@('-ExpectedRuntimeIdentifier',$ExpectedRuntimeIdentifier)}
if($Profiler){$arguments+=@('-Profiler','-ProfilerModulePath',(ConvertTo-CiArgument ($ProfilerModulePath)),'-ClrProfilerPath',(ConvertTo-CiArgument ($ClrProfilerPath)))}
if($SkipTty){if($Suite -eq 'Mutation'){throw 'TtyMutationCannotRunWithSkipTty'};$arguments+='-SkipTty'}
$arguments+=@('-Suite',$Suite)
$arguments+=@('-TimeoutSeconds',$TimeoutSeconds)
if($Case){$arguments+=@('-Case',(ConvertTo-CiArgument $Case))}
$arguments+=@('-ContainerRuntime',$ContainerRuntime)
$options=@{FilePath=$runner;ArgumentList=$arguments;PassThru=$true;RedirectStandardOutput=([IO.Path]::Combine($run,'worker.stdout.log'));RedirectStandardError=([IO.Path]::Combine($run,'worker.stderr.log'))};if($IsWindows){$options.WindowStyle='Hidden'}
if(!$Headless -and !$IsWindows){throw 'A local visible monitor requires the Windows host launcher.'}
$worker=Start-Process @options
$monitor=$null
if(!$Headless){$monitorPath=[IO.Path]::Combine($PSScriptRoot,'Watch-Tests.ps1');$monitor=Start-Process -FilePath $runner -WindowStyle Normal -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument ($monitorPath)),'-RunDirectory',(ConvertTo-CiArgument ($run))) -PassThru;"Monitor: pwsh -NoProfile -File `"$monitorPath`" -RunDirectory `"$run`""}
$summary=Wait-WorkspaceWorker -Worker $worker -RunDirectory $run -WorkspaceRoot $WorkspaceRoot -Runner $runner -Monitor $monitor -TimeoutSeconds $TimeoutSeconds
[pscustomobject]@{State=$summary.State.State;Platform=$summary.State.Platform;Passed=$summary.State.Passed;Failed=$summary.State.Failed;RunDirectory=$run}
if($summary.State.State -ne 'Success'){throw "Container tests failed: $run"}

}
