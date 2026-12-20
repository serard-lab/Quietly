# Get-DotNetBaseImages.ps1

<!-- script-source:begin -->
Source file: [`Get-DotNetBaseImages.ps1`](../../scripts/Get-DotNetBaseImages.ps1)
<!-- script-source:end -->

## Purpose

Inspect bounded official Debian/Alpine tag metadata without starting a container client
or downloading layers.

## Usage and parameters

```powershell
./scripts/Get-DotNetBaseImages.ps1 -Image debian -Name bookworm -Limit 20
./scripts/Get-DotNetBaseImages.ps1 -Image alpine -Name 3.24 -Limit 20
```

Image accepts debian/alpine. Name is an encoded Docker Hub name filter. Limit bounds the
first page to 1–100 entries. HasMore reports pagination; the output is not an exhaustive
registry inventory. WhatIf performs no request; Confirm approves the metadata operation.

## Dependencies and effects

Imports scripts/lib/DotNetLocks.psm1 and reads the official Docker Hub API over HTTPS.
Returns image/tag/digest/update-time/reported-platform metadata. No files or locks are
written, and no layer is pulled.

## Findings

- scripts/Get-DotNetBaseImages.ps1:17 guards the request. The library's fixed public
  endpoint and URL-encoded name filter avoid shell evaluation and arbitrary endpoint selection.
- Tag metadata is discovery evidence. The lock updater independently fetches the registry
  index, verifies its byte digest and required platforms before pinning it.
- There is no automatic distribution-major choice or build-compatibility claim.

## Verdict

Use to choose a tag for explicit lock planning; use the lock updater to verify/pin its index.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [DotNetLocks.psm1](lib/DotNetLocks.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Lists bounded official Debian/Alpine tag metadata without downloading image layers.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
