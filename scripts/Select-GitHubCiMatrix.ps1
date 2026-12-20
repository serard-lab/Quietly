#requires -Version 7.7
<#
.SYNOPSIS
Resolves verified digests and emits disjoint GitHub container and non-publishing Docker matrices.
.DESCRIPTION
With -TargetsOnly it writes only the native Linux platform, RID and runner matrix, as the output 'matrix', without
reading an image declaration or contacting the registry. Image and report jobs fan out over that output instead of
repeating the four rows.
.PARAMETER WorkspaceRoot
Selected checkout, including shared recipe and consumer image declarations.
.PARAMETER Suite
Suite whose image requirements are declared in build/companions.yaml.
.PARAMETER OutputPath
GitHub output file, normally GITHUB_OUTPUT.
.PARAMETER TargetsOnly
Writes the native Linux target matrix alone. It takes no suite: the targets are the same for every suite.
.EXAMPLE
./scripts/Select-GitHubCiMatrix.ps1 -TargetsOnly -OutputPath $env:GITHUB_OUTPUT
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[string]$Suite='All',[string]$OutputPath=$env:GITHUB_OUTPUT,[switch]$TargetsOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/GitHubCi.psm1')) -DisableNameChecking -ErrorAction Stop
$targets=Get-GitHubCiLinuxMatrix
if($TargetsOnly){
    if($PSBoundParameters.ContainsKey('Suite')){throw 'GitHubMatrixTargetsOnlyTakesNoSuite'}
    if(!$OutputPath){throw 'GitHubOutputPathRequired'}
    if(!$PSCmdlet.ShouldProcess($OutputPath,'Write the native Linux target matrix to the GitHub outputs')){return}
    [IO.File]::AppendAllText($OutputPath,"matrix=$($targets|ConvertTo-Json -Depth 4 -Compress)`n",[Text.UTF8Encoding]::new($false))
    Write-Host ('GitHub Linux targets: '+(@($targets.include|ForEach-Object {$_.rid+'@'+$_.runner}) -join ', '))
    return
}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop;Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CiImages.psm1')) -DisableNameChecking -ErrorAction Stop
if(!$PSCmdlet.ShouldProcess($WorkspaceRoot,'Resolve registry image identities and write GitHub matrix outputs')){return}
$images=@(foreach($target in $targets.include){
    $rid=$target.rid
    $plan=& ([IO.Path]::Combine($PSScriptRoot,'New-CiSuiteImage.ps1')) -WorkspaceRoot $WorkspaceRoot -RuntimeIdentifier $rid -Suite $Suite -PlanOnly
    $identity=Get-QuietCiRegistryDigest $plan $env:QUIETCLI_REGISTRY_TOKEN $env:GITHUB_ACTOR -IncludeConfiguration
    [pscustomobject]@{Rid=$rid;Platform=$plan.Platform;Runner=$target.runner;Reference=$(if($identity){$identity.Reference}else{$null})}
})
$matrix=Get-GitHubCiExecutionMatrix $images
Write-WorkspaceJson ([IO.Path]::Combine($WorkspaceRoot,'artifacts/github-matrix/selection.json')) $matrix
if(!$OutputPath){throw 'GitHubOutputPathRequired'}
$values="container_matrix=$($matrix.Container|ConvertTo-Json -Depth 5 -Compress)`ndocker_matrix=$($matrix.Fallback|ConvertTo-Json -Depth 5 -Compress)`nhas_container=$($matrix.HasContainer.ToString().ToLowerInvariant())`nhas_docker_container_runtime=$($matrix.HasFallback.ToString().ToLowerInvariant())`n"
[void][IO.File]::AppendAllTextAsync($OutputPath,$values,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
Write-Host ('GitHub Linux selection: '+($matrix|ConvertTo-Json -Depth 5 -Compress))
