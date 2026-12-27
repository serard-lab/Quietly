#requires -Version 7.7
<#
.SYNOPSIS
Copies .wsl/wsl.conf.tpl to the Windows .wslconfig and .wsl/<distribution>.wsl.conf to /etc/wsl.conf of each distribution.
.DESCRIPTION
.wsl/wsl.conf.tpl replaces %UserProfile%\.wslconfig; .wsl/<distribution>.wsl.conf replaces /etc/wsl.conf of that
distribution. A template is copied whole, comments included, never merged: WSL applies its own default to every key it
does not set. A changed file is backed up first and an unchanged file is not written. Each changed target reports
the command that applies it: wsl.exe --shutdown or --terminate.
.PARAMETER WorkspaceRoot
Checkout holding the .wsl directory; defaults to this checkout.
.PARAMETER Scope
All (default), Windows or Distributions.
.PARAMETER Distribution
Only these distributions; each needs its template and must be registered. Tab completes the names of the
.wsl/<distribution>.wsl.conf templates.
.PARAMETER UserProfile
Folder holding .wslconfig; defaults to the user profile.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$WorkspaceRoot,
    [ValidateSet('All','Windows','Distributions',IgnoreCase=$false)][string]$Scope,
    [ArgumentCompleter({
        param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
        Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WslConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
        Get-QuietWslDistributionCompletion -WorkspaceRoot ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Argument $PSBoundParameters
    })][string[]]$Distribution,
    [string]$UserProfile
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WslConfiguration.psm1')) -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptSetWslConfiguration @PSBoundParameters
