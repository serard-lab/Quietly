#requires -Version 7.7
<#
.SYNOPSIS
Checks that every PowerShell script and module sets strict mode first, requires the latest stable PowerShell, stops on errors when it is an entry point and never passes a member name to ForEach-Object.
.DESCRIPTION
The latest stable version is the StableVersion of build/powershell-hosts.lock.json. Each .ps1 and .psm1 file must
open with #requires -Version <Major.Minor> of that version on its first line and Set-StrictMode -Version Latest on
its second; a source with a param block, a using statement or a named block declares it as its first statement
after them. A .ps1 entry point with a param block, Pester files aside, assigns 'Stop' to
$ErrorActionPreference at its top level. No source passes a member name to ForEach-Object, % or foreach: under -WhatIf,
ForEach-Object Name outputs nothing. Sources are parsed, never executed. Throws one PowerShellStrictnessInvalid error
that lists every violation.
.PARAMETER WorkspaceRoot
Checkout or exported staged snapshot to inspect.
.EXAMPLE
./scripts/Test-PowerShellStrictness.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot))
Set-StrictMode -Version Latest
# The inspection writes nothing, so a preview runs it too: under -WhatIf, as in a commit preview, it must not pass unchecked.
if(!$WhatIfPreference -and !$PSCmdlet.ShouldProcess($WorkspaceRoot,'Inspect the strictness of every PowerShell source')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/PowerShellStrictness.psm1')) -DisableNameChecking -ErrorAction Stop
Test-QuietPowerShellStrictness -WorkspaceRoot $WorkspaceRoot
