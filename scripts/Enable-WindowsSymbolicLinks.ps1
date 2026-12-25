#requires -Version 7.7
<#
.SYNOPSIS
Lets a process without administrator rights create symbolic links, by turning on Windows Developer Mode.
.DESCRIPTION
Run it from an ordinary session: only the registry write is elevated, through one Windows elevation prompt. The script
then creates and deletes a real link with the rights of the caller. It writes nothing when Developer Mode is already on.
.EXAMPLE
./scripts/Enable-WindowsSymbolicLinks.ps1 -WhatIf
.EXAMPLE
./scripts/Enable-WindowsSymbolicLinks.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Enable-WindowsSymbolicLinks.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptEnableWindowsSymbolicLinks @PSBoundParameters
