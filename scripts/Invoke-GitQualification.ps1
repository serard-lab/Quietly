#requires -Version 7.7
<#
.SYNOPSIS
Qualification gate: fails explicitly while inventory, option or platform coverage is incomplete.
.PARAMETER ConfigurationPath
Prepared Podman/Dockur qualification configuration with capability evidence.
.PARAMETER WorkspaceRoot
Quietly workspace.
#>
[CmdletBinding(SupportsShouldProcess)]param([string]$ConfigurationPath,[string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Invoke-GitQualification')){return}
$ErrorActionPreference='Stop';Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
$directory=[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot 'qualification'),([DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss')))
[void][IO.Directory]::CreateDirectory($directory)
# Only the folder that holds Core, the dependency of Quietly.Git: PowerShell would walk the whole checkout to find a command.
$env:PSModulePath=[IO.Path]::Combine($WorkspaceRoot,'src','Core','src')+[IO.Path]::PathSeparator+$env:PSModulePath
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'src/Git/src/Quietly.Git/Quietly.Git.psd1')) -Force -DisableNameChecking -ErrorAction Stop
$coverage=@(Get-QuietGitCoverage)
$missing=@($coverage|Where-Object{$_.Qualification -ne 'Qualified'})
$configurationAvailable=$ConfigurationPath -and (Test-Path -LiteralPath $ConfigurationPath)
$report=@{SchemaVersion=1;EntireInventoryQualified=$false;State='Incomplete';Commands=$coverage.Count;Unqualified=$missing.Count;ConfigurationAvailable=[bool]$configurationAvailable;Missing=@($missing);RequiredPlatforms=@('windows-dockur','debian-glibc','alpine-musl');Versions=@(40..56|ForEach-Object{"2.$_.0"});Reason='Full semantic handlers and per-option/platform evidence are not yet complete. Smoke suites are not a substitute for full qualification.'}
Write-WorkspaceJson ([IO.Path]::Combine($directory,'qualification.json')) $report
if(!$configurationAvailable){throw "QualificationConfigurationMissing: see $directory/qualification.json"}
if($missing.Count){throw "QualificationIncomplete: $($missing.Count) inventoried commands still lack full qualification. See $directory/qualification.json"}
throw 'QualificationRunnerNotImplemented: refusing to certify unexecuted version/platform scenarios.'
