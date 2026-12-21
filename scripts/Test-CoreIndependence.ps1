#requires -Version 7.7
<#
.SYNOPSIS
Builds Core, or installs the shared CI build of Core, in an owned source copy containing no real Git companion and runs its qualification.
.PARAMETER WorkspaceRoot
Checkout providing sources and pinned native resources.
.PARAMETER Case
Optional local development filter. Omitted runs the complete Core suite; CI never uses a filter.
.PARAMETER BuildArtifactDirectory
Directory holding the shared CI build archive (build.zip and its receipt.json) of the checkout revision. The copy
installs it and verifies Core's distributions against its own Git-free sources instead of compiling them.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[string]$Case,[string]$BuildArtifactDirectory)
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceLayout.psm1')) -DisableNameChecking -ErrorAction Stop

$artifactDirectory=if($BuildArtifactDirectory){[IO.Path]::GetFullPath($BuildArtifactDirectory,$PWD.Path)}
$action=if($artifactDirectory){'install the shared build of Core'}else{'build Core'}
if(!$PSCmdlet.ShouldProcess($WorkspaceRoot,('Copy sources without Git, '+$action+' and run independent qualification'))){return}
$ErrorActionPreference='Stop'
if($artifactDirectory -and ![IO.Directory]::Exists($artifactDirectory)){throw ('CoreIndependenceBuildArtifactMissing: '+$artifactDirectory)}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop

$owner=[guid]::NewGuid().ToString('N')
$evidenceDirectory=if($env:GITHUB_ACTIONS -ceq 'true'){[IO.Path]::Combine($WorkspaceRoot,('artifacts/core-independence/'+$owner))}else{[IO.Path]::Combine((Get-QuietReportRoot $WorkspaceRoot tests),('core-independence-'+$owner))}
$directory=[IO.Path]::Combine(([IO.Path]::GetTempPath()),('qc-core-'+$owner.Substring(0,12)))
[void][IO.Directory]::CreateDirectory($directory)
[void][IO.Directory]::CreateDirectory($evidenceDirectory)
$allowed=@('scripts/','build/','docs/','.github/')+@(Get-QuietWorkspaceProjects $WorkspaceRoot|Where-Object Name -CNE 'Quietly.Git'|ForEach-Object {$_.Path+'/'})
# Only the files Git lists: an ignored scratch tree is neither walked nor hashed.
foreach($file in Get-QuietSourceFiles $WorkspaceRoot -Listed (Get-QuietListedSourcePaths $WorkspaceRoot)){
    $segments=$file.Path.Split('/')
    if($segments -contains '.env'){continue}
    if($segments.Count -gt 1 -and !@($allowed|Where-Object {$file.Path.StartsWith($_,[StringComparison]::Ordinal)}).Count){continue}
    if($segments.Count -eq 1 -and $file.Path -cnotmatch '\A(?:README.*\.md|AGENTS.*\.md|CREDITS\.md|LICENSE|global\.json|Directory\.(?:Build|Packages)\.props|Quietly\.slnx|repositories\.lock\.json|\.gitignore|\.gitattributes|\.editorconfig)\z'){continue}
    $target=[IO.Path]::Combine($directory,$file.Path)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    Copy-Item -LiteralPath ((Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath $file.Path)) -Destination $target
}
if(Test-Path -LiteralPath (Resolve-QuietWorkspacePath $directory 'Quietly.Git')){throw 'CoreIndependenceGitSourcePresent'}
# Core's pinned third-party resources are ignored by Git, so the listed copy lacks them. The copy takes the checkout's
# ones, then its own restore script checks each against its pinned digest and fetches only a missing or mismatched one.
# The source-built quietcli-pty files are tracked: the copy already holds them.
$coreRoot=Resolve-QuietWorkspacePath -WorkspaceRoot $WorkspaceRoot -RelativePath 'Quietly'
$copyRoot=Resolve-QuietWorkspacePath -WorkspaceRoot $directory -RelativePath 'Quietly'
$resourceLock=Get-Content -LiteralPath ([IO.Path]::Combine($copyRoot,'resources/dependencies.lock.json')) -Raw -Encoding utf8|ConvertFrom-Json
foreach($resource in @($resourceLock.Files|Where-Object Package -CNE 'quietcli-pty')){
    $source=[IO.Path]::Combine($coreRoot,$resource.Path)
    if(![IO.File]::Exists($source)){continue}
    $target=[IO.Path]::Combine($copyRoot,$resource.Path)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    Copy-Item -LiteralPath $source -Destination $target
}
$null=& ([IO.Path]::Combine($directory,'scripts/Restore-CoreResources.ps1')) -WorkspaceRoot $directory -Confirm:$false

if($env:GITHUB_ACTIONS -ceq 'true'){& ([IO.Path]::Combine($directory,'scripts/Initialize-CiEnvironment.ps1')) -Target GitHub -ContainerRuntime docker -Confirm:$false|Out-Null}
$previousPath=$env:PATH;$previousDotnetRoot=$env:DOTNET_ROOT
try{
    $localSdk=Get-QuietWorkspaceDotNetHost $WorkspaceRoot
    if($localSdk){$env:PATH=$localSdk.Directory+[IO.Path]::PathSeparator+$env:PATH;$env:DOTNET_ROOT=$localSdk.Directory}
$sourceRevision=Read-QuietRepositoryValue $WorkspaceRoot @('rev-parse','--verify','HEAD')
$hostRid=@([Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier)
if($artifactDirectory){
    # The shared build compiled Core from these same sources. The copy installs only the distributions its own catalogue
    # declares, then verifies them against its Git-free closure and restores that closure's packages: a Core input taken
    # from Git, or a reference to it, leaves the build stale and fails here instead of being compiled.
    & ([IO.Path]::Combine($directory,'scripts/Sync-CiBuildArtifact.ps1')) -Mode Import -WorkspaceRoot $directory -Directory $artifactDirectory -Revision $sourceRevision
    & ([IO.Path]::Combine($directory,'scripts/Build-Workspace.ps1')) -WorkspaceRoot $directory -Suite Core -RequireVerifiedBuild -RuntimeIdentifier $hostRid
}else{
    & ([IO.Path]::Combine($directory,'scripts/Build-Workspace.ps1')) -WorkspaceRoot $directory -Suite Core -RuntimeIdentifier $hostRid
}
if($env:GITHUB_ACTIONS -ceq 'true'){
    if($Case){throw 'CoreIndependenceCiMustBeComplete'}
    & ([IO.Path]::Combine($directory,'scripts/Invoke-GitHubCi.ps1')) -WorkspaceRoot $directory -Suite Core -SkipBuild -SkipTty -RunDirectory ([IO.Path]::Combine($directory,'artifacts/tests'))
}else{
    $parameters=@{WorkspaceRoot=$directory;Suite='Core';SkipBuild=$true;SkipTty=$true;RunDirectory=([IO.Path]::Combine($directory,'artifacts/tests'))}
    if($Case){$parameters.Case=$Case}
    & ([IO.Path]::Combine($directory,'scripts/Invoke-WorkspaceCi.ps1')) @parameters
}
Write-WorkspaceJson ([IO.Path]::Combine($evidenceDirectory,'independence.json')) @{GitModulePresent=$false;Suite='Core';ReusedBuild=[bool]$artifactDirectory;Partial=[bool]$Case;Workspace=$directory;SourceWorkspace=$WorkspaceRoot;SourceRevision=$sourceRevision}
[pscustomobject]@{State='Success';GitModulePresent=$false;ReusedBuild=[bool]$artifactDirectory;Partial=[bool]$Case;Directory=$directory}
}finally{
    $env:PATH=$previousPath;$env:DOTNET_ROOT=$previousDotnetRoot
    $reports=[IO.Path]::Combine($directory,'artifacts/tests')
    if(Test-Path -LiteralPath $reports){Copy-Item -LiteralPath $reports -Destination ([IO.Path]::Combine($evidenceDirectory,'tests')) -Recurse}
}
