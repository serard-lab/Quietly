# First-WindowsBootstrap.ps1

<!-- script-source:begin -->
Source file: [`First-WindowsBootstrap.ps1`](../../scripts/First-WindowsBootstrap.ps1)
<!-- script-source:end -->

## Purpose and usage

Runs the initial Windows QuietCli workstation setup, including workstation provisioning,
Windows configuration, .NET readiness, workspace restore and build. Run it from the repository
root so its child-script paths resolve correctly.

```powershell
./scripts/First-WindowsBootstrap.ps1 -WhatIf
./scripts/First-WindowsBootstrap.ps1 -Confirm
./scripts/First-WindowsBootstrap.ps1
```

`-WhatIf` previews the bootstrap as one operation and starts no step. `-Confirm` prompts once
before the sequence. Without either switch, execution preserves the existing direct-run behavior.

## Dependencies and side effects

The sequence invokes `winget`, then `Install-DevelopmentWorkstation.ps1`,
`Fix-WindowsDefender.ps1`, `Enable-WindowsLongPaths.ps1`, `Install-DotNet.ps1`,
`Test-DotNetReadiness.ps1`, `Initialize-Workspace.ps1`, `Build-Workspace.ps1` and
`Invoke-Quiet.ps1`. It may install Podman Desktop and development tools, alter Windows settings,
restore packages and compile the workspace. It does not reboot Windows.

## Critical review and verdict

- The top-level `ShouldProcess` guard at `scripts/First-WindowsBootstrap.ps1:19` wraps the full
  sequence, so preview and confirmation apply before directory creation, package installation,
  configuration or build steps.
- The script uses paths relative to the current directory for its child scripts
  (`scripts/First-WindowsBootstrap.ps1:22-30`); invoke it from the repository root.
- The sequence is intentionally an all-in-one bootstrap; for later maintenance, use the
  component-specific entry points described by the [workstation guide](../README-development-workstation.md).
- `test/scripts/integration/entrypoints/First-WindowsBootstrap.Tests.ps1` runs a preview against
  fixture child scripts and verifies that none execute.

The guard provides a safe, single confirmation boundary while keeping the existing bootstrap
sequence and default direct execution intact.

<!-- script-contract:begin -->
## Execution contract

Purpose: Bootstraps a Windows workstation for QuietCli development.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
