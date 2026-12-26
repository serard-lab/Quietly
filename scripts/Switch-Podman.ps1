#requires -Version 7.7
<#
.SYNOPSIS
Makes an existing Podman machine the one the scripts use, and can start it and make it Podman's default connection.
.DESCRIPTION
Writes 'machine: <Name>' to the ignored .container.local.yaml of the checkout, which every script reads before it
calls podman. The machine must exist, and the scripts refuse it while it is stopped: -Start starts it. Returns
{Name, Connection, Configuration, Outcome, Running, Started, Default}. Each change supports -WhatIf and -Confirm.
.PARAMETER Name
Podman machine name. Tab completes the existing machines.
.PARAMETER Start
Starts the machine when it is stopped.
.PARAMETER Default
Makes the machine the default Podman connection.
.PARAMETER WorkspaceRoot
Checkout holding .container.local.yaml; defaults to this checkout.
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
    })][Parameter(Mandatory)][string]$Name,
    [switch]$Start,
    [switch]$Default,
    [string]$WorkspaceRoot,
    [string]$Podman
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/Podman.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptSwitchPodman @PSBoundParameters
