#requires -Version 7.7
<#
.SYNOPSIS
Checks the decomposition and the size limits of AGENTS.md and .agents/*.md without changing any file.
.DESCRIPTION
Fails with AgentInstructionsInvalid and every violation: a file over the line or token limit, an invalid front
matter, an unknown facet, a scope that matches nothing, a broken link, a file AGENTS.md does not link to, an
@ import, or a RAC identifier that .agents/rac.md does not explain exactly once.
.PARAMETER WorkspaceRoot
Checkout or exported staged snapshot to inspect.
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Test-AgentInstructions')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/AgentInstructions.psm1')) -DisableNameChecking -ErrorAction Stop
Test-QuietAgentInstructionFiles -WorkspaceRoot $WorkspaceRoot
