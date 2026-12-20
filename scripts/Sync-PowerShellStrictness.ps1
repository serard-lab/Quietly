#requires -Version 7.7
<#
.SYNOPSIS
Rewrites every PowerShell script and module so that it requires the latest stable PowerShell, sets strict mode first, stops on errors when it is an entry point and uses script blocks with ForEach-Object.
.DESCRIPTION
Without -Apply, writes nothing and fails with PowerShellStrictnessNonCompliant when a source would change. With -Apply,
adds or raises #requires -Version to the StableVersion of build/powershell-hosts.lock.json and inserts
Set-StrictMode -Version Latest before the first statement, followed in an entry point by $ErrorActionPreference='Stop';
it turns ForEach-Object Name into ForEach-Object {$_.Name}. -Apply -WhatIf previews every write. What cannot be
rewritten is reported in Remaining. Test-PowerShellStrictness.ps1 is the check.
.PARAMETER WorkspaceRoot
Checkout to rewrite.
.PARAMETER Apply
Writes the rewritten sources.
.PARAMETER Exclude
Workspace-relative paths, with forward slashes, never rewritten.
.EXAMPLE
./scripts/Sync-PowerShellStrictness.ps1 -Apply -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot),[switch]$Apply,[string[]]$Exclude=@())
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/PowerShellStrictness.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptSyncPowerShellStrictness @PSBoundParameters
