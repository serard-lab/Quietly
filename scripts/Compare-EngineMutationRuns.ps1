#requires -Version 7.7
<#
.SYNOPSIS
Compares the times of the engine mutation batches of finished CI runs, one line of figures per run.
.DESCRIPTION
Reads the jobs of each run through the GitHub CLI and returns the longest, shortest, average and total minutes of its
batches, their deviation, and the start of the last batch and the end of all of them counted from the first start.
It changes nothing, locally or on GitHub.
.PARAMETER RunId
Finished workflow runs, in the order to show them; separate several by commas.
.PARAMETER Repository
GitHub owner/repository of the runs.
.EXAMPLE
pwsh -NoProfile -File scripts/Compare-EngineMutationRuns.ps1 -RunId 51885820149,51975536358
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string[]]$RunId,[string]$Repository='serard-lab/Quietly')
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($RunId -join ',','Compare the engine mutation batches of the runs (read-only)')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/EngineMutationRuns.psm1')) -DisableNameChecking -ErrorAction Stop
Compare-QuietEngineMutationRuns -RunId $RunId -Repository $Repository
