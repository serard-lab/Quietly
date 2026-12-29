#requires -Version 7.7
<#
.SYNOPSIS
Validates a module-specific publication tag and optionally writes bounded GitHub job outputs.
.PARAMETER Tag
Exact pushed tag, such as Quietly/v0.2.0-preview; must match its script module and manifest.
.PARAMETER WorkspaceRoot
Selected Quietly source checkout.
.PARAMETER OutputPath
Optional GitHub output file receiving the validated module and version.
.PARAMETER ReadBatch
Reads the annotated tag and verifies every batch tag points to Revision on origin before emitting leader outputs.
.PARAMETER Revision
Exact workflow commit required with ReadBatch. WhatIf makes no Git or remote probes.
.PARAMETER DeliveryBranch
With ReadBatch, branch of origin that must contain Revision, such as develop: a tag on a commit that no pull request
merged into it is refused. The branch is fetched from origin, which also serves a shallow checkout of the tag. A name
that is not a plain branch name, the empty name included, is refused.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Tag,[string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[string]$OutputPath,[switch]$ReadBatch,[string]$Revision,[string]$DeliveryBranch)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Get-QuietReleasePlan.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptGetQuietReleasePlan @PSBoundParameters
