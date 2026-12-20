#requires -Version 7.7
<#
.SYNOPSIS
Reports the GitHub Actions caches saved in the scope of one pull request and, with Apply, deletes them.
.PARAMETER Repository
GitHub owner/repository. The GitHub CLI reads its token from GH_TOKEN or from its own login.
.PARAMETER Number
Pull request number; its cache scope is refs/pull/<number>/merge.
.PARAMETER Apply
Deletes the listed caches. Without it the script only reports them.
.EXAMPLE
./scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7
.EXAMPLE
./scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -Apply -Confirm:$false
#>
[CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]
param(
    [Parameter(Mandatory)][string]$Repository,
    [Parameter(Mandatory)][int]$Number,
    [switch]$Apply
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/PullRequestCaches.psm1')) -DisableNameChecking -ErrorAction Stop
# The guard is here, so WhatIf and Confirm act on the whole deletion; a refused or previewed deletion still reports.
$delete=$Apply -and $PSCmdlet.ShouldProcess("refs/pull/$Number/merge of $Repository",'Delete the GitHub Actions caches of the pull request')
Remove-QuietPullRequestCaches -Repository $Repository -Number $Number -Apply:$delete -Confirm:$false
