# Set-QuietCoreDependency.ps1

<!-- script-source:begin -->
Source file: [`Set-QuietCoreDependency.ps1`](../../scripts/Set-QuietCoreDependency.ps1)
<!-- script-source:end -->

## Purpose and usage

Declares the minimum Core version that one module requires. Each module declares its own: run the script once for each.

```powershell
./scripts/Set-QuietCoreDependency.ps1 -Module Git -CoreVersion 0.2.0 -WhatIf
./scripts/Set-QuietCoreDependency.ps1 -Module Vagrant -CoreVersion 0.2.0
./scripts/Set-QuietCoreDependency.ps1 -Module Quietly.Tests -CoreVersion 0.1.0
```

- `-Module` takes one business module alias (`Git`) or one full name, a test companion included (`Quietly.Tests`).
- `-CoreVersion` takes three numeric parts. PowerShell compares a minimum without its prerelease label, so a label is refused.
- `-WorkspaceRoot` defaults to the checkout containing the script.

## Order with a release

The minimum can never be above the Core manifest of the checkout.

- To raise it, change the Core version first, then the minimum.
- To release a lower Core version, use [New-QuietRelease.ps1](New-QuietRelease.md): it lowers every minimum in the release commit. Without `-LowerMinimum`, `Invoke-QuietRelease.ps1` refuses the version with `ReleaseVersionBelowDeclaredMinimum` and names each declarer.

## Dependencies and effects

The [ModuleVersion library](lib/ModuleVersion.md) edits the `ModuleVersion` value of the `RequiredModules` entry and keeps every other character. It writes one manifest. Git and the Gallery are outside this operation.

## Findings

- A module required by name alone, with `RequiredVersion` or twice fails with `CoreDependencyNotDeclared`: the script does not choose a form for it.
- `QuietSession.MinimumVersion` in the engine is a separate minimum, for generated scripts and scaffolded modules. This script does not edit it. The release check reads it, and `-LowerMinimum` lowers it. An engine test case fails when it is above the Core manifest.

## Verdict

Use this command for the declared minimum of one module. Use [New-Version.ps1](New-Version.md) for the version of a module.

<!-- script-contract:begin -->
## Execution contract

Purpose: Declares the minimum Core version that one module of the workspace requires.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
