#requires -Version 7.7
<#
.SYNOPSIS
Read-only resizing monitor; closes automatically after a saved terminal result.
.PARAMETER RunDirectory
Directory containing status.json and summary.json.
#>
[CmdletBinding()]param([Parameter(Mandatory)][string]$RunDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Watch-Tests.psm1')) -DisableNameChecking -ErrorAction Stop
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Ci.Process.psm1')) -DisableNameChecking -ErrorAction Stop
# The worker's live lines carry Unicode marks; the new console window starts on the OEM code page, which prints them as look-alike letters.
Initialize-CiConsoleEncoding
Invoke-QuietScriptWatchTests @PSBoundParameters
