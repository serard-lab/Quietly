#requires -Version 7.7
<#
.SYNOPSIS
Checks or writes the mandatory CREDITS.md paragraph in docs and root READMEs.
.DESCRIPTION
Every docs/**/*.md file (recursively, by default) and root README*.md file must
end with a regex-identifiable block, surrounded by <!-- credits:begin --> / <!-- credits:end -->
markers, linking the mandatory CREDITS.md file. Default (no -Apply) mode only reports each file's
compliance state and writes nothing. -Apply writes the missing or stale block into every
non-compliant file, honoring -WhatIf/-Confirm through SupportsShouldProcess. -Apply -WhatIf
previews exactly what -Apply would write. Existing generated blocks are replaced by one footer
at the end of the file, preserving the Markdown around them.
The distributed docs/agents/AGENTS.md and SKILL.md use the public absolute credits URL because
they must remain self-contained when copied into consumer projects; other docs use relative links.
.PARAMETER DocsPath
Documentation directory scanned for *.md files. Defaults to docs under this repository root.
Every docs/**/*.md file is scanned by default, including the agents, audits and ci subfolders; use
-NoRecurse to check only its direct children.
.PARAMETER RootPath
Repository root scanned for README*.md files. Defaults to this
script's workspace root.
.PARAMETER CreditsPath
Path to the mandatory CREDITS.md file. Defaults to CREDITS.md at this repository root.
.PARAMETER NoRecurse
Checks only the direct children of docs/*.md, skipping the agents, audits and ci subfolders.
.PARAMETER Apply
Writes the missing or stale credits block into each non-compliant file. Without this switch the
script only reports; it never writes.
.EXAMPLE
./scripts/Sync-DocsCredits.ps1
Reports the compliance state of every covered Markdown file without writing.
.EXAMPLE
./scripts/Sync-DocsCredits.ps1 -Apply -WhatIf
Previews exactly which files -Apply would write and why, without writing them.
.EXAMPLE
./scripts/Sync-DocsCredits.ps1 -Apply
Writes the missing or stale credits block into every non-compliant file.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '', Justification = 'CreditsPath names a generated documentation file path and contains no credential material.')]
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$DocsPath = ([IO.Path]::Combine((Split-Path $PSScriptRoot -Parent),'docs')),
    [string]$RootPath = (Split-Path $PSScriptRoot -Parent),
    [string]$CreditsPath = ([IO.Path]::Combine((Split-Path $PSScriptRoot -Parent),'CREDITS.md')),
    [switch]$NoRecurse,
    [switch]$Apply
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Sync-DocsCredits.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptSyncDocsCredits @PSBoundParameters
