#requires -Version 7.7
<#
.SYNOPSIS
Prints how many tokens each .agents/*.md file takes, and their total, counted by a real tokenizer.
.DESCRIPTION
Counts with the o200k_base tokenizer that Core pins, and restores its libraries when they are missing. Another model,
Claude included, has another tokenizer: read the counts as an approximation there, not as what that model is billed.
.PARAMETER WorkspaceRoot
Checkout that holds .agents and the pinned resources of Core.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Measure-AgentTokens')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/AgentTokens.psm1')) -DisableNameChecking -ErrorAction Stop
Format-QuietAgentTokenTable -File @(Get-QuietAgentTokenCounts -WorkspaceRoot $WorkspaceRoot)
