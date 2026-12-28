#requires -Version 7.7
<#
.SYNOPSIS
Checks companion profiles, paths and images, and checks or synchronizes the pull request checklist.
.PARAMETER WorkspaceRoot
Selected checkout.
.PARAMETER Apply
Writes the pull request checklist; default checks only.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[switch]$Apply)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($Apply -and !$PSCmdlet.ShouldProcess($WorkspaceRoot,'Synchronize the companion checklist')){return}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/CompanionWorkflows.psm1')) -DisableNameChecking -ErrorAction Stop
Sync-QuietCompanionWorkflows -WorkspaceRoot $WorkspaceRoot -Apply:$Apply -WhatIf:$WhatIfPreference -Confirm:$false
# The check registry takes this result as the evidence that the check ran: a previewed -Apply returns none.
[pscustomobject]@{Check='CompanionWorkflows';State='Success'}
