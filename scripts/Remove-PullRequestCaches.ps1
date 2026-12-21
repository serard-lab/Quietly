#requires -Version 7.7
<#
.SYNOPSIS
Reports the GitHub Actions caches saved in the scope of one pull request and, with Apply, deletes them.
.DESCRIPTION
With SupersededFamily only the caches of those key families that a newer cache of the same family and scope replaces
are selected. With HeadBranch the script also reports, and with Apply deletes, the script mutation seed artifacts of
the pull request runs of that branch.
.PARAMETER Repository
GitHub owner/repository. The GitHub CLI reads its token from GH_TOKEN or from its own login.
.PARAMETER Number
Pull request number; its cache scope is refs/pull/<number>/merge.
.PARAMETER SupersededFamily
Cache key families, such as serard-lab-quietcli-buildkit-v2, whose superseded caches are selected instead of every cache.
.PARAMETER HeadBranch
Head branch of the pull request: its script mutation seed artifacts are selected too.
.PARAMETER RepositoryId
Id of the repository, required with HeadBranch: the runs of a fork's branch of the same name are left out.
.PARAMETER Apply
Deletes the selected caches and seeds. Without it the script only reports them.
.EXAMPLE
./scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7
.EXAMPLE
./scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -Apply -Confirm:$false
.EXAMPLE
./scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -SupersededFamily serard-lab-quietcli-buildkit-v2,serard-lab-quietcli-ci-archive-v1 -Apply -WhatIf
.EXAMPLE
./scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -HeadBranch fix/x -RepositoryId 1
#>
[CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]
param(
    [Parameter(Mandatory)][string]$Repository,
    [Parameter(Mandatory)][int]$Number,
    [string[]]$SupersededFamily,
    [string]$HeadBranch,
    [long]$RepositoryId,
    [switch]$Apply
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/PullRequestCaches.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/MutationSeeds.psm1')) -DisableNameChecking -ErrorAction Stop
# The guards are here, so WhatIf and Confirm act on each whole deletion; a refused or previewed deletion still reports.
$delete=$Apply -and $PSCmdlet.ShouldProcess("refs/pull/$Number/merge of $Repository",'Delete the GitHub Actions caches of the pull request')
$caches=@{Repository=$Repository;Number=$Number;Apply=$delete}
if($PSBoundParameters.ContainsKey('SupersededFamily')){$caches.SupersededFamily=$SupersededFamily}
Remove-QuietPullRequestCaches @caches -Confirm:$false
if(!$PSBoundParameters.ContainsKey('HeadBranch')){return}
$deleteSeeds=$Apply -and $PSCmdlet.ShouldProcess("$HeadBranch of $Repository",'Delete the script mutation seeds of the pull request runs')
Remove-QuietMutationSeeds -Repository $Repository -Branch $HeadBranch -RepositoryId $RepositoryId -Apply:$deleteSeeds -Confirm:$false
