#requires -Version 7.7
<#
.SYNOPSIS
Checks or synchronizes generated workspace and companion solutions.
.PARAMETER WorkspaceRoot
Selected checkout.
.PARAMETER Apply
Writes generated definitions; default only checks.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),[switch]$Apply)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($Apply -and !$PSCmdlet.ShouldProcess($WorkspaceRoot,'Synchronize workspace solutions')){return}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceSolutions.psm1')) -DisableNameChecking -ErrorAction Stop
Sync-QuietWorkspaceSolutions -WorkspaceRoot $WorkspaceRoot -Apply:$Apply -WhatIf:$WhatIfPreference -Confirm:$false
# The check registry takes this result as the evidence that the check ran: a previewed -Apply returns none.
[pscustomobject]@{Check='WorkspaceSolutions';State='Success'}
