#requires -Version 7.7
<#
.SYNOPSIS
Validates the published public Core package without changing the user's installed modules.
.PARAMETER WorkspaceRoot
QuietCli2 monorepo root.
.PARAMETER Version
Exact published version.
.PARAMETER Headless
Reserved for CI without a monitor process or monitor reopen instruction.
#>
[CmdletBinding(SupportsShouldProcess)]param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+(?:-[A-Za-z][A-Za-z0-9-]*)?$')][string]$Version,[switch]$Headless)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Invoke-PublishedGallery')){return}
$ErrorActionPreference='Stop';Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
$run=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'gallery-validation'),([DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,6)))
[void][IO.Directory]::CreateDirectory($run)
$runner=(Get-Command pwsh -CommandType Application|Select-Object -First 1).Source
$workerPath=[IO.Path]::Combine($WorkspaceRoot,'src/Core/test/Quietly.Tests/audit/Probe-PublishedGallery.ps1')
$arguments=@('-NoProfile','-File',(ConvertTo-CiArgument ($workerPath)),'-WorkspaceRoot',(ConvertTo-CiArgument ($WorkspaceRoot)),'-RunDirectory',(ConvertTo-CiArgument ($run)),'-Version',$Version)
$options=@{FilePath=$runner;ArgumentList=$arguments;PassThru=$true;RedirectStandardOutput=([IO.Path]::Combine($run,'worker.stdout.log'));RedirectStandardError=([IO.Path]::Combine($run,'worker.stderr.log'))}
if($IsWindows){$options.WindowStyle='Hidden'}elseif(!$Headless){throw 'Use the Windows host launcher for a local visible monitor.'}
$worker=Start-Process @options;$monitor=$null
$monitorPath=[IO.Path]::Combine($PSScriptRoot,'Watch-Tests.ps1')
if(!$Headless){
    $monitor=Start-Process -FilePath $runner -WindowStyle Normal -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument ($monitorPath)),'-RunDirectory',(ConvertTo-CiArgument ($run))) -PassThru
    "Monitor: pwsh -NoProfile -File `"$monitorPath`" -RunDirectory `"$run`""
}
$summary=Wait-WorkspaceWorker -Worker $worker -RunDirectory $run -WorkspaceRoot $WorkspaceRoot -Runner $runner -Monitor $monitor -TimeoutSeconds 300
[pscustomobject]@{State=$summary.State.State;Passed=$summary.State.Passed;Failed=$summary.State.Failed;RunDirectory=$run;Proof=$summary.Proof}
if($summary.State.State -ne 'Success'){throw ('Published gallery validation failed: '+$run)}
