# Objectif : Exécuter des reproductions d’audit confinées et ouvrir leur suivi PowerShell visible.
#requires -Version 7.7
<#
.SYNOPSIS
Runs isolated security and design checks without modifying product sources.
.PARAMETER WorkspaceRoot
QuietCli2 workspace to audit.
.PARAMETER RunDirectory
New directory for synthetic fixtures and evidence.
.PARAMETER SkipBuild
Uses already verified compiled fixtures.
#>
[CmdletBinding()]param([string]$WorkspaceRoot=(Split-Path (Split-Path $PSScriptRoot -Parent) -Parent),[string]$RunDirectory,[switch]$SkipBuild)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
if(!$SkipBuild){$null=& ([IO.Path]::Combine($WorkspaceRoot,'scripts/Build-Workspace.ps1')) -WorkspaceRoot $WorkspaceRoot}
if(!$RunDirectory){$RunDirectory=[IO.Path]::Combine($WorkspaceRoot,'artifacts/audit/'+[DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,6))}
if(Test-Path -LiteralPath $RunDirectory){throw 'AuditRunDirectoryExists'}
[void][IO.Directory]::CreateDirectory($RunDirectory)
if(!$IsWindows){throw 'Use the Windows host to open the required visible audit monitor.'}
$pwsh=(Get-Command pwsh -CommandType Application|Select-Object -First 1).Source
$worker=Start-Process -FilePath $pwsh -WindowStyle Hidden -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument ([IO.Path]::Combine($PSScriptRoot,'Invoke-AuditWorker.ps1'))),'-WorkspaceRoot',(ConvertTo-CiArgument ($WorkspaceRoot)),'-RunDirectory',(ConvertTo-CiArgument ($RunDirectory))) -RedirectStandardOutput ([IO.Path]::Combine($RunDirectory,'worker.stdout.log')) -RedirectStandardError ([IO.Path]::Combine($RunDirectory,'worker.stderr.log')) -PassThru
$watch=[IO.Path]::Combine($WorkspaceRoot,'scripts/Watch-Tests.ps1')
$monitor=Start-Process -FilePath $pwsh -WindowStyle Normal -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument ($watch)),'-RunDirectory',(ConvertTo-CiArgument ($RunDirectory))) -PassThru
"Monitor: pwsh -NoProfile -File `"$watch`" -RunDirectory `"$RunDirectory`""
$deadline=[DateTimeOffset]::UtcNow.AddMinutes(4)
while(!$worker.HasExited){
    if([DateTimeOffset]::UtcNow -gt $deadline){$worker.Kill($true);$state=@{Project='Quietly';Task='Audit sécurité et logiciel';Workspace=$WorkspaceRoot;ProjectDirectory=$WorkspaceRoot;Platform='win-x64';ProcessId=$worker.Id;StartedUtc=$deadline.AddMinutes(-4).ToString('o');FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o');State='Timeout';Passed=$null;Failed=$null;Case='Audit worker timed out';Error='See worker logs'};Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) @{State=$state};Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'status.json')) $state;break}
    if($monitor.HasExited){$monitor=Start-Process -FilePath $pwsh -WindowStyle Normal -ArgumentList @('-NoProfile','-File',(ConvertTo-CiArgument ($watch)),'-RunDirectory',(ConvertTo-CiArgument ($RunDirectory))) -PassThru}
    [void][Threading.Tasks.Task]::Delay(500).GetAwaiter().GetResult()
}
if(!(Test-Path -LiteralPath ([IO.Path]::Combine($RunDirectory,'summary.json')))){
    $state=@{Project='Quietly';Task='Audit sécurité et logiciel';Workspace=$WorkspaceRoot;ProjectDirectory=$WorkspaceRoot;Platform='win-x64';ProcessId=$worker.Id;StartedUtc=$deadline.AddMinutes(-4).ToString('o');FinishedUtc=[DateTimeOffset]::UtcNow.ToString('o');State='Crash';Passed=$null;Failed=$null;Case='Audit worker exited without a report';Error='See worker logs'}
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'summary.json')) @{State=$state}
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'status.json')) $state
}
$report=Get-Content ([IO.Path]::Combine($RunDirectory,'summary.json')) -Encoding utf8 -Raw|ConvertFrom-Json
[pscustomobject]@{State=$report.State.State;Checks=$report.Checks.Count;Resolved=$report.Resolved;Unresolved=$report.Unresolved;RunDirectory=$RunDirectory}
if($report.State.State -ne 'Success'){throw "Audit infrastructure failed: $RunDirectory"}
