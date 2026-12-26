#requires -Version 7.7
<#
.SYNOPSIS
Compares the time that build/engine-mutation-times.json predicts for each engine mutation batch with the time it took.
.DESCRIPTION
Returns the predicted and measured seconds of each batch of the reports, their ratio and the sources of the batch.
Ratios far from 1 call for a refresh with Update-EngineMutationTimes.ps1. It writes nothing.
.PARAMETER ReportRoot
Downloaded batch artifacts, such as the output of gh run download; every engine-qualification.json below it is read.
.PARAMETER WorkspaceRoot
Checkout that holds the table and every source the reports name; defaults to the parent of this scripts directory.
.EXAMPLE
./scripts/Get-EngineMutationDrift.ps1 -ReportRoot ./.claude_tmp/engine-mutation | Sort-Object Ratio -Descending
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string[]]$ReportRoot,[string]$WorkspaceRoot=([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..'))))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($ReportRoot -join ', ','Compare the predicted and measured time of the batches (read-only)')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/EngineQualification.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/EngineMutationTimes.psm1')) -DisableNameChecking -ErrorAction Stop
Get-QuietEngineMutationDrift -WorkspaceRoot $WorkspaceRoot -Sources @(Get-QuietEngineMutationSources -WorkspaceRoot $WorkspaceRoot) -Path $ReportRoot
