#requires -Version 7.7
<#
.SYNOPSIS
Enables long paths for Windows applications that opt in to long-path support.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Enable-WindowsLongPaths.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptEnableWindowsLongPaths @PSBoundParameters
