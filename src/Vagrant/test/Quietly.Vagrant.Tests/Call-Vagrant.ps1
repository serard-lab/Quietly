#requires -Version 7.7
<#
.SYNOPSIS
Runs the local Vagrant fixture through a fresh PowerShell process.
.DESCRIPTION
Starts the fixture runner in a separate PowerShell process. Use -WhatIf to preview without
launching the runner.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$runnerPath = [IO.Path]::Combine($PSScriptRoot, 'Invoke-Vagrant.ps1')
if (!$PSCmdlet.ShouldProcess($runnerPath, 'Run Vagrant fixture in a fresh PowerShell process')) {
    return
}

& pwsh -NoProfile -NoLogo -File $runnerPath
if ($LASTEXITCODE -ne 0) {
    throw "VagrantFixtureProcessFailed: PowerShell exited with code $LASTEXITCODE."
}
