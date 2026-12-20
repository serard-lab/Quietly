#requires -Version 7.7
<#
.SYNOPSIS
Adds the workspace's development exclusions to Microsoft Defender Antivirus.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Fix-WindowsDefender.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptFixWindowsDefender @PSBoundParameters
