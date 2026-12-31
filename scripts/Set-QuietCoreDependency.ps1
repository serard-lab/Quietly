#requires -Version 7.7
<#
.SYNOPSIS
Declares the minimum Core version that one module of the workspace requires.
.DESCRIPTION
Edits the RequiredModules entry of the selected manifest and nothing else. Run it once for each module, on its own.
.PARAMETER Module
Business module alias, such as Git or Vagrant, or full module name, such as Quietly.Tests.
.PARAMETER CoreVersion
Three-part minimum version without a prerelease label, not above the version of the Core manifest.
.PARAMETER WorkspaceRoot
Workspace containing the module manifests. Defaults to this script's checkout.
.EXAMPLE
./scripts/Set-QuietCoreDependency.ps1 -Module Git -CoreVersion 0.2.0 -WhatIf
.EXAMPLE
./scripts/Set-QuietCoreDependency.ps1 -Module Vagrant -CoreVersion 0.2.0
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Module,
    [Parameter(Mandatory)][string]$CoreVersion,
    [string]$WorkspaceRoot = [IO.Path]::GetDirectoryName($PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/ModuleVersion.psm1')) -DisableNameChecking -ErrorAction Stop
$plan=Get-QuietCoreDependencyPlan -Module $Module -CoreVersion $CoreVersion -WorkspaceRoot $WorkspaceRoot
$updated=$plan.Changed -and $PSCmdlet.ShouldProcess($plan.ManifestPath,'Require '+$plan.Requirement)
if($updated){Update-QuietCoreDependency -Plan $plan}
[pscustomobject]@{Module=$plan.Module;ManifestPath=$plan.ManifestPath;Requirement=$plan.Requirement;Changed=$plan.Changed;Updated=$updated}
