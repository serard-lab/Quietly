#requires -Version 7.7
<#
.SYNOPSIS
Creates per-module GitHub releases from exact packages already published on PowerShell Gallery.
.PARAMETER TriggerTag
Original module tag owning this release workflow.
.PARAMETER Revision
Exact qualified workflow commit.
.PARAMETER PackageDirectory
Downloaded unchanged Gallery packages and publication receipts.
.PARAMETER ReleaseTagsJson
Optional validated annotated batch; empty selects the standalone trigger tag.
.PARAMETER WorkspaceRoot
Checkout whose literal manifests own the release tags.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$TriggerTag,[Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{40}\z')][string]$Revision,
    [Parameter(Mandatory)][string]$PackageDirectory,[string]$ReleaseTagsJson='',[string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/GalleryRelease.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Gallery.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/GitHubRelease.psm1')) -DisableNameChecking -ErrorAction Stop
$tags=@($TriggerTag)
if($ReleaseTagsJson){
    if($ReleaseTagsJson.Length -gt 32768 -or !$ReleaseTagsJson.TrimStart().StartsWith('[')){throw 'GalleryReleaseBatchInvalid'}
    $tags=@($ReleaseTagsJson|ConvertFrom-Json)
}
$batch=Resolve-QuietGalleryReleaseBatch -WorkspaceRoot $WorkspaceRoot -Tag $TriggerTag -Revision $Revision -Tags $tags
if(!$batch.IsLeader){throw 'GalleryReleaseBatchLeaderRequired'}
if(!$PSCmdlet.ShouldProcess($TriggerTag,'Publish GitHub releases for verified Gallery packages')){return}
Assert-QuietGitHubReleaseContext -TriggerTag $TriggerTag -Revision $Revision
$directory=[IO.Path]::GetFullPath($PackageDirectory,$PWD.Path)
$prepared=@(foreach($release in $batch.Releases){
    $packageDirectory=if($ReleaseTagsJson){[IO.Path]::Combine($directory,$release.Module)}else{$directory}
    $plan=Test-QuietGalleryPackageSet $packageDirectory -Version $release.Version
    if($plan.Module -cne $release.Module){throw 'GalleryReleaseTagPackageMismatch'}
    $receiptPath=[IO.Path]::Combine($packageDirectory,'publication.json')
    Assert-QuietGalleryPublicationReceipt -Path $receiptPath -Module $release.Module -Version $release.Version -SHA256 $plan.Packages[0].SHA256
    @{Tag=$release.Tag;Version=$release.Version;Assets=@(([IO.Path]::Combine($packageDirectory,$plan.Packages[0].File)),([IO.Path]::Combine($packageDirectory,'package-set.json')),$receiptPath)}
})
foreach($release in $prepared){Publish-QuietGitHubRelease @release -Revision $Revision -Confirm:$false}
