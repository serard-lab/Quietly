#requires -Version 7.7
<#
.SYNOPSIS
Activates the Windows High performance power plan.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Enable-WindowsPerformanceMode.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptEnableWindowsPerformanceMode @PSBoundParameters
