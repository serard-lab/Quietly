#requires -Version 7.7
<#
.SYNOPSIS
Tests whether the modules that depend on one module could install and load it at its next version.
.DESCRIPTION
Packs empty stand-ins for the module and its dependents into a local folder, then installs and loads them with the
PSResourceGet and PowerShell of this host. Publishes nothing, contacts no remote repository and changes no manifest.
.PARAMETER Module
Business module alias, such as Core, or full module name, whose next version is tested.
.PARAMETER Version
Next version, with its prerelease label if it has one, such as 0.0.1-preview.
.PARAMETER Minimum
Three-part minimum that every dependent would declare. Without it, each dependent keeps its declared minimum, lowered to
the next version when it is above, as New-QuietRelease.ps1 does.
.PARAMETER OutputDirectory
New directory for the stand-ins and the packages. Defaults to a unique directory under .tmp in the workspace.
.PARAMETER WorkspaceRoot
Workspace containing the module manifests. Defaults to this script's checkout.
.EXAMPLE
./scripts/Test-NextVersion.ps1 -Version 0.0.1-preview
.EXAMPLE
./scripts/Test-NextVersion.ps1 -Module Core -Version 0.3.0-preview2 -Minimum 0.2.0
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Module = 'Core',
    [Parameter(Mandatory)][string]$Version,
    [string]$Minimum,
    [string]$OutputDirectory,
    [string]$WorkspaceRoot = [IO.Path]::GetDirectoryName($PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/NextVersion.psm1')) -DisableNameChecking -ErrorAction Stop
$plan=Get-QuietNextVersionPlan -Module $Module -Version $Version -Minimum $Minimum -OutputDirectory $OutputDirectory -WorkspaceRoot $WorkspaceRoot
if(!$PSCmdlet.ShouldProcess($plan.OutputDirectory,$plan.Description)){return}
$results=@(Test-QuietNextVersion -Plan $plan)
$results
Assert-QuietNextVersion -Result $results
