# Test-NextVersion.ps1

<!-- script-source:begin -->
Source file: [`Test-NextVersion.ps1`](../../scripts/Test-NextVersion.ps1)
<!-- script-source:end -->

## Purpose and usage

Answers one question before a release: could the modules that depend on a module still be installed and loaded at its next version?

```powershell
./scripts/Test-NextVersion.ps1 -Version 0.0.1-preview -WhatIf
./scripts/Test-NextVersion.ps1 -Version 0.0.1-preview
./scripts/Test-NextVersion.ps1 -Module Core -Version 0.3.0-preview2 -Minimum 0.2.0
```

- `-Module` takes a business module alias or full name, `Core` by default.
- `-Version` is the next version, with its prerelease label if it has one.
- `-Minimum` gives every dependent the same minimum. Without it, each one keeps the minimum of its manifest, lowered to the next version when it is above, as [New-QuietRelease.ps1](New-QuietRelease.md) does.
- `-OutputDirectory` must not exist yet. The default is a unique directory under `.tmp/`.
- `-WorkspaceRoot` defaults to the checkout containing the script.

The script returns one record per dependent, with `Installs`, `Loads` and the `Reason` of a refusal. It fails with `NextVersionRefused` when one of them does not load.

## Dependencies and effects

The [NextVersion library](lib/NextVersion.md) reads the workspace manifests and writes only to the output directory, which it leaves for inspection. It registers a local PSResource repository with a unique name for the current user and removes it at the end. It contacts no remote repository, installs nothing for the user and changes no manifest.

## Findings

- PSResourceGet 1.3.1 does not compare a dependency with its declared minimum: it installs the latest version, a prerelease included. Only the load proves a minimum, so `Installs` can be true for a set that does not load.
- PowerShell compares a minimum without the prerelease label: `0.0.1-preview` satisfies a minimum of `0.0.1`.
- The packages are empty stand-ins. The script says nothing about the compatibility of the code, and a local folder does not reproduce the server side of PowerShell Gallery.
- A process killed during the test leaves its `QuietlyNextVersion*` repository registered: remove it with `Unregister-PSResourceRepository`.

## Verdict

Run it before a release that lowers the version of a module or changes a declared minimum.

<!-- script-contract:begin -->
## Execution contract

Purpose: Tests whether the modules that depend on one module could install and load it at its next version.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
