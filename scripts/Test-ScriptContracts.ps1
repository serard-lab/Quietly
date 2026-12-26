#requires -Version 7.7
<#
.SYNOPSIS
Checks absent objective boilerplate and the preview-support review without applying changes.
.PARAMETER WorkspaceRoot
Repository to inspect.
#>
[CmdletBinding()]
param([string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
& ([IO.Path]::Combine($PSScriptRoot,'Sync-ScriptContracts.ps1')) -WorkspaceRoot $WorkspaceRoot
