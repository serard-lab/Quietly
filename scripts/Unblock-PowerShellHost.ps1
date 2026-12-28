#requires -Version 7.7
<#
.SYNOPSIS
Removes the downloaded-from-Internet mark (Zone.Identifier) from every file of one extracted PowerShell directory.
.DESCRIPTION
Windows Explorer copies the mark of a browser-downloaded archive onto each extracted file; PowerShell then refuses some of its own modules' format files. Only the given directory is changed, links inside it are not followed, and nothing else is removed.
.PARAMETER Path
Extracted PowerShell directory, with pwsh.exe or pwsh at its root.
#>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Path)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Unblock-PowerShellHost.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptUnblockPowerShellHost @PSBoundParameters
