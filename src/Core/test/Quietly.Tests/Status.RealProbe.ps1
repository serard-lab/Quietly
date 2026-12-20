#requires -Version 7.7
<#
.SYNOPSIS
Compares real git status output against an independent runner using only the Core module.
.PARAMETER WorkspaceRoot
Explicit local QuietCli2 monorepo.
.PARAMETER RepositoryPath
Existing repository to inspect; no fixture or repository mutation is performed.
.PARAMETER RunDirectory
Private directory for this probe's telemetry.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$RepositoryPath,[Parameter(Mandatory)][string]$RunDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$utf8=[Text.UTF8Encoding]::new($false)
[Console]::InputEncoding=$utf8;[Console]::OutputEncoding=$utf8;$OutputEncoding=$utf8
if(Get-Module Quietly,Quietly.*){throw 'ContaminatedStatusProbe'}
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
. ([IO.Path]::Combine($PSScriptRoot,'Status.Aggregation.ps1'))
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/TestConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Initialize-QuietTestConfiguration -DatabasePath ([IO.Path]::Combine($RunDirectory,'real-status.sqlite')) -Hosting $(if($env:QUIETCLI_EXPECT_ENGINE_MODE){$env:QUIETCLI_EXPECT_ENGINE_MODE}else{'Auto'})
$env:GIT_OPTIONAL_LOCKS='0'
$env:GIT_TERMINAL_PROMPT='0'
$env:GIT_PAGER='cat'
$git=(Get-Command git -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source
$manifest=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/Quietly.psd1')
$importWatch=[Diagnostics.Stopwatch]::StartNew()
Import-Module $manifest
$importWatch.Stop()
$module=Get-Module Quietly
if($module.Path -cne [IO.Path]::ChangeExtension([IO.Path]::GetFullPath($manifest),'.psm1')){throw 'UnexpectedRealStatusCorePath'}
if(@(Get-QuietHandler).Count -or (Get-Module Quietly.Git)){throw 'UnexpectedRealStatusHandler'}

. ([IO.Path]::Combine($PSScriptRoot,'Status.Execution.ps1'))
Invoke-QuietStatusComparison -RepositoryPath $RepositoryPath -GitPath $git -CoreImportMs $importWatch.Elapsed.TotalMilliseconds | ConvertTo-Json -Depth 12 -Compress
