#requires -Version 7.7
<#
.SYNOPSIS
Selects the newest mutation seed artifact a batch may restore and writes its run to the GitHub outputs.
.DESCRIPTION
A seed is the report directory a script mutation batch of tooling-ci.yml, or an engine mutation batch of
companions-ci.yml, uploads after its campaign. The run may restore one saved by an earlier run of its own branch and
head repository, or by a trusted branch of this repository.
The script prints the seed it selects, or that there is none, and writes artifact-id and run-id to OutputPath only
when it found one.
.PARAMETER Repository
GitHub owner/repository that runs the workflow. The GitHub CLI reads its token from GH_TOKEN or from its own login.
.PARAMETER Name
Exact artifact name of the batch's seed.
.PARAMETER RepositoryId
Id of that repository.
.PARAMETER HeadRepositoryId
Id of the repository the code of the run comes from: the head of a pull request, else the repository itself.
.PARAMETER Branch
Branch of the run: the head branch of a pull request, else the branch or tag the run is for.
.PARAMETER TrustedBranch
Branches of the repository whose seeds the run may also restore: the base branch of a pull request and the default
branch. Empty names are ignored.
.PARAMETER OutputPath
GitHub output file, normally GITHUB_OUTPUT. Without it the selection is only printed.
.EXAMPLE
./scripts/Select-MutationSeed.ps1 -Repository owner/repository -Name serard-lab-quietly-script-mutation-seed-Linux-batch-01 -RepositoryId 1 -HeadRepositoryId 1 -Branch develop
.EXAMPLE
./scripts/Select-MutationSeed.ps1 -Repository owner/repository -Name serard-lab-quietly-script-mutation-seed-Linux-batch-01 -RepositoryId 1 -HeadRepositoryId 1 -Branch fix/x -TrustedBranch develop -OutputPath $env:GITHUB_OUTPUT -Confirm:$false
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Repository,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][long]$RepositoryId,
    [Parameter(Mandatory)][long]$HeadRepositoryId,
    [Parameter(Mandatory)][string]$Branch,
    [AllowEmptyCollection()][AllowEmptyString()][string[]]$TrustedBranch=@(),
    [string]$OutputPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/MutationSeeds.psm1')) -DisableNameChecking -ErrorAction Stop
$seed=Find-QuietMutationSeed -Repository $Repository -Name $Name -RepositoryId $RepositoryId -HeadRepositoryId $HeadRepositoryId -Branch $Branch -TrustedBranch $TrustedBranch
if(!$seed){Write-Host "Mutation seed: none for $Name";return}
Write-Host ("Mutation seed: artifact $($seed.Id) of run $($seed.RunId), branch $($seed.Branch), saved "+$seed.Created.ToString('o',[cultureinfo]::InvariantCulture))
if($OutputPath -and $PSCmdlet.ShouldProcess($OutputPath,'Write the run of the mutation seed to the GitHub outputs')){
    [IO.File]::AppendAllText($OutputPath,"artifact-id=$($seed.Id)`nrun-id=$($seed.RunId)`n",[Text.UTF8Encoding]::new($false))
}
