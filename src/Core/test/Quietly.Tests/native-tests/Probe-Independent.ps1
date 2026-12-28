#requires -Version 7.7
# Objective: Prove native qualification works before any product engine or module is built.
<#
.SYNOPSIS
Runs mandatory C validation in a source-only stage with forbidden AI commands trapped.
.PARAMETER WorkspaceRoot
Minimal staged source tree, without product assemblies or module manifests.
.PARAMETER RunDirectory
Owned report directory.
.PARAMETER ExpectedRuntimeIdentifier
Required native Linux architecture and libc.
#>
[CmdletBinding()]param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$RunDirectory,[Parameter(Mandatory)][string]$ExpectedRuntimeIdentifier)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
[void][IO.Directory]::CreateDirectory($RunDirectory)
$productFiles=@(Get-ChildItem $WorkspaceRoot -Recurse -File|Where-Object Extension -In @('.dll','.csproj','.psd1','.psm1'))
if($productFiles.Count){throw 'IndependentNativeProbeContainsProductBuildsOrModules'}
Remove-Item Alias:pump,Alias:quiet -ErrorAction SilentlyContinue
$script:forbiddenCalls=0
function pump {
    <#
    .SYNOPSIS
    Rejects any accidental AI command in native CI.
    #>
    $script:forbiddenCalls++;throw 'AICommandInvokedDuringCI'
}
function quiet {
    <#
    .SYNOPSIS
    Rejects any accidental AI command in native CI.
    #>
    $script:forbiddenCalls++;throw 'AICommandInvokedDuringCI'
}
$loaded=@(Get-Module -Name 'Quietly','Quietly.*')
if($loaded.Count){throw 'ProductModuleLoadedBeforeIndependentNativeProbe'}
& ([IO.Path]::Combine($PSScriptRoot,'Invoke-PtyMutation.ps1')) -WorkspaceRoot $WorkspaceRoot -RunDirectory $RunDirectory -CompilerPath gcc -RequireFuzz -ExpectedRuntimeIdentifier $ExpectedRuntimeIdentifier -Worker
$summary=Get-Content ([IO.Path]::Combine($RunDirectory,'summary.json')) -Raw -Encoding utf8|ConvertFrom-Json
Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Assert-PtyQualification.psm1')) -DisableNameChecking -ErrorAction Stop
Assert-PtyQualification $summary
$loaded=@(Get-Module -Name 'Quietly','Quietly.*')
Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'independence.json')) @{ProductBuildFiles=$productFiles.Count;LoadedProductModules=$loaded.Count;ForbiddenAICommandCalls=$script:forbiddenCalls;Runtime=[Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier}
if($loaded.Count -or $script:forbiddenCalls){throw 'NativeQualificationUsedProductRuntime'}
