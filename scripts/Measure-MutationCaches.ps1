#requires -Version 7.7
<#
.SYNOPSIS
Measures, per script mutation target or batch, the GitHub Actions caches of a saved listing and those that repeat the size of the previous one.
.PARAMETER Path
Saved JSON of GET /repos/{owner}/{repo}/actions/caches: one page, or the array of pages written by gh api --paginate --slurp.
.PARAMETER Top
Number of groups listed, those with the most entries first. The totals always cover every group.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Path,[ValidateRange(1,100000)][int]$Top=10)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($Path,'Read a saved GitHub Actions cache listing')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/MutationCaches.psm1')) -DisableNameChecking -ErrorAction Stop
Measure-QuietMutationCaches -Entry @(Read-QuietMutationCacheListing -Path ([IO.Path]::GetFullPath($Path,$PWD.Path))) -Top $Top
