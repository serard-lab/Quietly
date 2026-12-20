#requires -Version 7.7
<#
.SYNOPSIS
Enables Windows hibernation.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Enable-WindowsHibernation.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptEnableWindowsHibernation @PSBoundParameters
