#requires -Version 7.7
<#
.SYNOPSIS
Restarts an existing Podman machine, which applies a changed WSL configuration.
.DESCRIPTION
The machine must exist. A running machine is stopped and started again; a stopped one is started. Returns {Name, Connection, Outcome, Running}. Supports -WhatIf and -Confirm.
.PARAMETER Name
Podman machine name; defaults to the machine of .container.yaml and .container.local.yaml, else
podman-machine-default. Tab completes the existing machines.
.PARAMETER WorkspaceRoot
Checkout holding the container configuration; defaults to this checkout.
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
    [string]$WorkspaceRoot,
    [string]$Podman
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Podman.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptRestartPodmanMachine @PSBoundParameters
