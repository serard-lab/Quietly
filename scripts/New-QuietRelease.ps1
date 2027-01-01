#requires -Version 7.7
<#
.SYNOPSIS
Governs one release: sets the manifest version, lowers the minimums above it, then runs the release flow.
.DESCRIPTION
One command for a release. It takes one version and one preview choice, then runs the flow of Invoke-QuietRelease.ps1
with LowerMinimum. One commit on a release/* branch updates the manifest of each selected module and every declared
minimum that is above the new version. The pull request, the merge, the tags and the receipt belong to that flow. The
pushed tags start the publication. An interrupted run continues with Invoke-QuietRelease.ps1 -Resume.
.PARAMETER Module
Discovered component aliases, full package names or All.
.PARAMETER Version
Version of the release: three numeric parts, or a full version when Preview is omitted.
.PARAMETER Preview
Omitted: Version as it is. Empty: the label preview without a number. A number: that preview. next: the next free number.
.PARAMETER Merge
Merges the pull request with a merge commit once the required check succeeds.
.PARAMETER WorkspaceRoot
Clean Quietly checkout; defaults to this script's checkout.
.EXAMPLE
./scripts/New-QuietRelease.ps1 -Version 0.0.1 -Preview '' -WhatIf
.EXAMPLE
./scripts/New-QuietRelease.ps1 -Version 0.0.1 -Preview next -Merge
.EXAMPLE
./scripts/New-QuietRelease.ps1 -Module Git -Version 0.0.1
#>
[CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]
param(
    [string[]]$Module=@('Core'),
    [Parameter(Mandatory)][Alias('Tag')][string]$Version,
    [AllowEmptyString()][string]$Preview,
    [switch]$Merge,
    [string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent)
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Invoke-QuietRelease.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptNewQuietRelease @PSBoundParameters
