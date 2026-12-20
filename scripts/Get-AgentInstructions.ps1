#requires -Version 7.7
<#
.SYNOPSIS
Prints a Markdown table of AGENTS.md and .agents/*.md: file, kind, scopes, facets, lines, bytes, tokens and budget.
.DESCRIPTION
Read-only. Tokens is an estimate of one token per four characters; Budget is its share of the per-file limit
enforced by Test-AgentInstructions.ps1. The last row totals lines, bytes and tokens.
.PARAMETER WorkspaceRoot
Checkout or exported staged snapshot to inspect.
.PARAMETER AsObject
Returns the measured records instead of the Markdown table.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot),[switch]$AsObject)
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Get-AgentInstructions')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/AgentInstructions.psm1')) -DisableNameChecking -ErrorAction Stop
$files=@(Get-QuietAgentInstructionFiles -WorkspaceRoot $WorkspaceRoot)
if($AsObject){$files}else{Format-QuietAgentInstructionTable -File $files}
