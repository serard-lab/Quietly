#requires -Version 7.7
<#
.SYNOPSIS
Creates a Podman machine on WSL with the WSL configuration of .wsl/, and can make it the default.
.DESCRIPTION
An existing machine is kept and only gets its configuration. .wsl/<WslTemplate>.wsl.conf is copied whole to the
machine's /etc/wsl.conf; by default the template of the machine's distribution, otherwise podman-machine-default.
The machine is never started or stopped: Start-PodmanMachine.ps1,
Stop-PodmanMachine.ps1 and Restart-PodmanMachine.ps1 do. Each change supports -WhatIf and -Confirm.
.PARAMETER Name
Podman machine name; defaults to podman-machine-default. Tab completes the existing machines; a new name creates one.
.PARAMETER Cpus
CPUs of a new machine.
.PARAMETER MemoryMB
Memory of a new machine in MiB.
.PARAMETER DiskSizeGB
Disk size of a new machine in GiB.
.PARAMETER Rootful
Makes a new machine prefer rootful containers.
.PARAMETER Default
Makes the machine the default Podman connection.
.PARAMETER WslTemplate
Name of the .wsl/<name>.wsl.conf template to copy.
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
    [int]$Cpus,
    [int]$MemoryMB,
    [int]$DiskSizeGB,
    [switch]$Rootful,
    [switch]$Default,
    [string]$WslTemplate,
    [string]$WorkspaceRoot,
    [string]$Podman
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Podman.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptNewPodmanMachine @PSBoundParameters
