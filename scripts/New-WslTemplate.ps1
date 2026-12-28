#requires -Version 7.7
<#
.SYNOPSIS
Creates .wsl/local/<distribution>.wsl.conf, a WSL template of this workstation that Git ignores, from another template.
.DESCRIPTION
The new template keeps the settings and comments of -From, podman-machine-default by default, under a header for the
distribution. A local template replaces the shared template of the same name for Set-WslConfiguration.ps1,
Set-PodmanMachine.ps1 and New-PodmanMachine.ps1. An existing local template is kept unless -Force, which backs it
up first. Nothing is applied to WSL.
.PARAMETER Distribution
WSL distribution the template configures, exactly as wsl.exe --list prints it: podman-<machine> for a Podman machine.
Tab completes the registered distributions.
.PARAMETER From
Name of the source template; defaults to podman-machine-default. Tab completes the templates.
.PARAMETER Force
Replaces an existing local template after a backup.
.PARAMETER WorkspaceRoot
Checkout holding the .wsl directory; defaults to this checkout.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ArgumentCompleter({
        param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WslConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
        Get-QuietWslRegisteredCompletion -Argument $PSBoundParameters
    })][string]$Distribution,
    [ArgumentCompleter({
        param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WslConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
        Get-QuietWslDistributionCompletion -WorkspaceRoot ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Argument $PSBoundParameters
    })][string]$From,
    [switch]$Force,
    [string]$WorkspaceRoot
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WslConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptNewWslTemplate @PSBoundParameters
