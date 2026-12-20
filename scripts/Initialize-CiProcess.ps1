#requires -Version 7.7
<#
.SYNOPSIS
Imports the engine-independent CI process commands without starting a process.
#>
[CmdletBinding(SupportsShouldProcess)]param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(!$PSCmdlet.ShouldProcess($PSScriptRoot,'Import CI process commands')){return}
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
