#requires -Version 7.7
<#
.SYNOPSIS
Checks official PowerShell GA and next-preview archives, and hashes the stable source archive; it changes no lock.
#>
[CmdletBinding(SupportsShouldProcess)]
param()
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess('Official PowerShell release resources','Read metadata and probe required resources')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/PowerShellReleases.psm1')) -ErrorAction Stop -DisableNameChecking
Get-QuietPowerShellReleaseResources -Confirm:$false
