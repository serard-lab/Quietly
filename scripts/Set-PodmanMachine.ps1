#requires -Version 7.7
<#
.SYNOPSIS
Applies the WSL configuration of .wsl/ to an existing Podman machine and can make it the default connection.
.DESCRIPTION
.wsl/<distribution>.wsl.conf is copied whole to the /etc/wsl.conf of the machine's distribution, as
Set-WslConfiguration.ps1 does: podman-<name>, or the name itself when it starts with podman. A change to a running
machine reports the podman restart that applies it. Each change supports -WhatIf and -Confirm.
.PARAMETER Name
Podman machine name; defaults to podman-machine-default. Tab completes the existing machines.
.PARAMETER Default
Makes the machine the default Podman connection.
.PARAMETER WorkspaceRoot
Checkout holding the .wsl directory; defaults to this checkout.
.PARAMETER Podman
Podman executable; defaults to podman on PATH.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ArgumentCompleter({
        param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
        if ($parameterName -ne 'Name') { return }
        $entry = Get-Command -Name ($commandAst.GetCommandName() ?? $commandName) -CommandType ExternalScript -ErrorAction SilentlyContinue
        if (!$entry) { return }
        Import-Module ([IO.Path]::Combine([IO.Path]::GetDirectoryName($entry.Path),'lib/Podman.psm1')) -DisableNameChecking -ErrorAction Stop
        Get-QuietPodmanMachineCompletion -Podman ($fakeBoundParameters['Podman'] ?? 'podman') -WordToComplete $wordToComplete
    })][string]$Name,
    [switch]$Default,
    [string]$WorkspaceRoot,
    [string]$Podman
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Podman.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptSetPodmanMachine @PSBoundParameters
