#requires -Version 7.7
<#
.SYNOPSIS
Builds an IL copy of Quietly to compare with the precompiled default build in cold-start A/B profiling.

.DESCRIPTION
ReadyToRun is the default build, so the built workspace is the baseline of the comparison and stays untouched. Copies
its Core module into a separate workspace of the same grouped layout, where the engine slot of the selected RID is
published as IL and left out of the ReadyToRun targets: the copy loads the portable IL engine, as a build without
ReadyToRun does. Every other file is the same on both sides. See docs/README-readytorun_profiling.md for the
statistical protocol this candidate feeds into.

.PARAMETER WorkspaceRoot
Built workspace to copy; its engine slot of the selected RID must be a current ReadyToRun build.

.PARAMETER CandidateRoot
New owned destination for the copy; existing paths and workspace overlap are rejected.

.PARAMETER RuntimeIdentifier
RID to publish as IL; defaults to the actual host RID, including musl and ARM64.

.PARAMETER Configuration
Build configuration, Release by default; the baseline must use the same one.

.PARAMETER SharedBuild
Takes the IL publication from the shared build artifact of the CI run instead of compiling it.

.OUTPUTS
The candidate module's .psd1 manifest path, to pass as -CandidateModule to Invoke-ColdStartGate.ps1.

.EXAMPLE
$candidate = ./scripts/New-IlCandidate.ps1
./scripts/Invoke-ColdStartGate.ps1 -BaselineLabel readytorun -CandidateModule $candidate -CandidateLabel il -MeasurePackageSize
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$WorkspaceRoot = (Split-Path $PSScriptRoot -Parent),
    [string]$CandidateRoot = ([IO.Path]::Combine(([IO.Path]::GetTempPath()),'quietly-il-candidate')),
    [ValidateSet('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')][string]$RuntimeIdentifier = [Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier,
    [ValidateSet('Release', 'Debug')][string]$Configuration = 'Release',
    [switch]$SharedBuild
)
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop

if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: New-IlCandidate')){return}
$ErrorActionPreference = 'Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop

$CandidateRoot=[IO.Path]::GetFullPath($CandidateRoot,$PWD.Path)
$sourceRoot=[IO.Path]::GetFullPath($WorkspaceRoot,$PWD.Path)
if($CandidateRoot -eq [IO.Path]::GetPathRoot($CandidateRoot) -or $sourceRoot.StartsWith($CandidateRoot.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -or $CandidateRoot.StartsWith($sourceRoot.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -or $CandidateRoot -eq $sourceRoot){throw 'IlCandidateUnsafeDestination'}
if(Test-Path -LiteralPath $CandidateRoot){throw 'IlCandidateDestinationExists: choose a new owned directory.'}
$moduleName = 'Quietly'
$sourceModule = Resolve-QuietWorkspacePath -WorkspaceRoot $sourceRoot -RelativePath $moduleName
$relativeModule = [IO.Path]::GetRelativePath($sourceRoot,$sourceModule).Replace('\','/')
$candidateModule = [IO.Path]::Combine($CandidateRoot,$relativeModule)
$manifestPath = [IO.Path]::Combine($candidateModule,$moduleName+'.psd1')
$portable = "$relativeModule/lib/engine"
$slot = "$portable/$RuntimeIdentifier"

# An IL, stale or differently configured baseline would make the comparison meaningless without failing it.
$baseline = Test-QuietBuildManifest $sourceRoot $slot
if($RuntimeIdentifier -cnotin @((Test-QuietBuildManifest $sourceRoot $portable).ReadyToRunTargets) -or !$baseline.ReadyToRun -or
    $baseline.RuntimeIdentifier -cne $RuntimeIdentifier -or $baseline.Configuration -cne $Configuration){throw "IlCandidateBaselineNotReadyToRun: $RuntimeIdentifier"}
$sharedSlot = "artifacts/ci-build-baseline/$RuntimeIdentifier"
if($SharedBuild){
    $shared = Test-QuietBuildManifest $sourceRoot $sharedSlot
    if($shared.ReadyToRun -or $shared.RuntimeIdentifier -cne $RuntimeIdentifier -or $shared.Configuration -cne $Configuration){throw "IlCandidateSharedBuildInvalid: $RuntimeIdentifier"}
}

[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($candidateModule))
Copy-Item -LiteralPath $sourceModule -Destination $candidateModule -Recurse -Force
$slotPath = [IO.Path]::Combine($CandidateRoot,$slot)
# The precompiled slot leaves the copy whole, so that no file of it stays beside the IL ones.
[IO.Directory]::Move($slotPath,[IO.Path]::Combine($CandidateRoot,'replaced-readytorun-slot'))
if($SharedBuild){
    Copy-Item -LiteralPath ([IO.Path]::Combine($sourceRoot,$sharedSlot)) -Destination $slotPath -Recurse -Force
}
else{
    foreach ($file in 'global.json','Directory.Packages.props','Directory.Build.props') {
        Copy-Item -LiteralPath ([IO.Path]::Combine($sourceRoot,$file)) -Destination $CandidateRoot
    }
    $target = Get-QuietRuntimeTargets $sourceRoot | Where-Object Rid -CEQ $RuntimeIdentifier
    $project = "$relativeModule/engine/Quietly.Engine.csproj"
    $inputs = @(Get-QuietBinaryInputs $CandidateRoot $project)
    $null = Invoke-WorkspaceNative dotnet @('publish', ([IO.Path]::Combine($CandidateRoot,$project)), '-f', 'net11.0',
        '-c', $Configuration, '-r', $RuntimeIdentifier, '--self-contained', 'false',
        ('-p:PlatformTarget=' + $target.PlatformTarget), '-p:PublishReadyToRun=false', '-o', $slotPath, '--nologo') $CandidateRoot
    Assert-QuietRuntimePublication $slotPath $target
    Write-QuietBuildManifest $CandidateRoot $project $slot -Inputs $inputs -Configuration $Configuration -RuntimeIdentifier $RuntimeIdentifier -PlatformTarget $target.PlatformTarget
}
# The loader takes a slot only when the portable manifest names it: without the RID it loads the portable IL engine.
$identity = [IO.Path]::Combine($CandidateRoot,$portable,'build-manifest.json')
$manifest = Get-Content -LiteralPath $identity -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
$manifest.ReadyToRunTargets = @($manifest.ReadyToRunTargets | Where-Object {$_ -cne $RuntimeIdentifier})
Write-WorkspaceJson $identity $manifest

if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "IlCandidateManifestMissing: $manifestPath" }
Write-Output $manifestPath
