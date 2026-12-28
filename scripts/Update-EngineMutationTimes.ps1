#requires -Version 7.7
<#
.SYNOPSIS
Refreshes build/engine-mutation-times.json, which balances the engine mutation batches, from the batch reports of one or more CI runs.
.DESCRIPTION
Shares the measured time of each batch among its sources in proportion to their current times, and returns the previous
and the new seconds of each measured source. Runs that group the sources otherwise tell them apart: give one root each. It downloads, commits and publishes nothing. A new table moves sources
between batches: the next campaign mutates again each batch whose sources changed, and can reuse the others.
.PARAMETER ReportRoot
Downloaded batch artifacts, such as the output of gh run download; every engine-qualification.json below it is read.
One root per CI run, the newest last: its batches are met exactly.
.PARAMETER WorkspaceRoot
Checkout that holds every source the reports name; defaults to the parent of this scripts directory.
.EXAMPLE
./scripts/Update-EngineMutationTimes.ps1 -ReportRoot ./.claude_tmp/engine-mutation
.EXAMPLE
./scripts/Update-EngineMutationTimes.ps1 -ReportRoot ./.claude_tmp/run-1,./.claude_tmp/run-2
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string[]]$ReportRoot,[string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..'))))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess('build/engine-mutation-times.json','Refresh the measured times of the engine sources')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/EngineQualification.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/EngineMutationTimes.psm1')) -DisableNameChecking -ErrorAction Stop
Update-QuietEngineMutationTimes -WorkspaceRoot $WorkspaceRoot -Sources @(Get-QuietEngineMutationSources -WorkspaceRoot $WorkspaceRoot) -Path $ReportRoot
