# Update-PowerShellCiLock.ps1

<!-- script-source:begin -->
Source file: [`Update-PowerShellCiLock.ps1`](../../scripts/Update-PowerShellCiLock.ps1)
<!-- script-source:end -->

## Purpose and usage

Updates only the PowerShell pins of the host and image locks, after verifying the published resources. The SDK and OS base image pins remain unchanged.

```powershell
./scripts/Update-PowerShellCiLock.ps1 -PlanOnly
./scripts/Update-PowerShellCiLock.ps1 -WhatIf
./scripts/Update-PowerShellCiLock.ps1 -Confirm
```

WorkspaceRoot defaults to this checkout. PlanOnly performs the availability audit and returns the proposed documents without writing them. WhatIf makes no HTTP call, import, directory or backup. The result names the RIDs built from source in `SourceBuilt`.

Stable host entries use actual Microsoft archive digests. An unpublished next-version preview has availability metadata but no invented archive or hash. Preview remains an explicit CI opt-in.

Every Linux image takes the GA archive of its RID. Microsoft publishes none for linux-musl-arm64. Its image therefore builds PowerShell from the GA source archive, whose SHA-512 the update records as `PowerShellSource_SHA512`. The libpsl-native source is pinned by hand as `PowerShellNative` and `PowerShellNative_SHA512`, because no release metadata names it. The update fails with `PowerShellNativeSourceUnpinned` while either pin is missing. It drops all three fields as soon as the archive is published. Any other missing archive fails the update. The image lock must be schema 3.

## Dependencies and side effects

Delegates to [PowerShellReleases](lib/PowerShellReleases.md). All required evidence is checked before either selected lock is written. Changed locks receive original-byte backups and UTF-8/LF temporary-file replacement. Replacement is atomic per file, not a cross-file transaction. No native execution, system installation, SDK update, image build or publication occurs.

## Critical review and verdict

`scripts/Update-PowerShellCiLock.ps1:1` is the explicit PowerShell counterpart to the independent .NET lock updater. Property and malformed-evidence fixtures test archive identity, missing packages, the source-build pins, preview isolation and preserved unrelated pins. Actual resource availability is audited separately; hosted runner and image qualification remain required.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [PowerShellReleases.psm1](lib/PowerShellReleases.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Verifies published GA/next-preview resources and updates PowerShell host/image pins.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
