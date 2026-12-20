#requires -Version 7.7
<#
.SYNOPSIS
Bootstraps a Windows workstation for QuietCli development.
.DESCRIPTION
Runs the workstation setup, Windows configuration, .NET readiness, workspace restore and build
steps in order. Run from the repository root. -WhatIf previews the complete operation without
running any step; -Confirm asks once before the bootstrap begins.
.EXAMPLE
./scripts/First-WindowsBootstrap.ps1 -WhatIf
.EXAMPLE
./scripts/First-WindowsBootstrap.ps1 -Confirm
#>
[CmdletBinding(SupportsShouldProcess)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if (!$PSCmdlet.ShouldProcess('Windows development workstation', 'Run the complete QuietCli bootstrap')) { return }
if(-not(test-path c:\code)) { mkdir c:\code }
winget install --id Redhat.Podman-Desktop
.\scripts\Install-DevelopmentWorkstation.ps1
.\scripts\Fix-WindowsDefender.ps1
.\scripts\Enable-WindowsLongPaths.ps1
.\scripts\Install-DotNet.ps1 -Channel 10.0
.\scripts\Install-DotNet.ps1 -Channel 11.0 -ActivateSession -ContainerRuntime podman
.\scripts\Test-DotNetReadiness.ps1
.\scripts\Initialize-Workspace.ps1 -Restore
.\scripts\Build-Workspace.ps1
.\scripts\Invoke-Quiet.ps1 -code { quiet git status } -Companion Git