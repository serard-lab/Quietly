# Test-PowerShellReleaseAvailability.ps1

<!-- script-source:begin -->
Source file: [`Test-PowerShellReleaseAvailability.ps1`](../../scripts/Test-PowerShellReleaseAvailability.ps1)
<!-- script-source:end -->

## Purpose and usage

Reads current Microsoft GA and next-preview metadata, checks native archive and NuGet availability, and computes the SHA-512 of the GA source archive. It changes no lock, installation or image.

```powershell
./scripts/Test-PowerShellReleaseAvailability.ps1
./scripts/Test-PowerShellReleaseAvailability.ps1 -WhatIf
```

The report separates published archives, with their official SHA-256 and successful HEAD probes, from absent assets. Preview selection considers only published previews newer than GA; an announced next tag is recorded unavailable until published. `Source` gives the URL and SHA-512 of the GA source archive, from which the linux-musl-arm64 image builds PowerShell. HTTP, TLS and rate-limit failures are explicit, never proof of absence.

## Dependencies and side effects

Imports [PowerShellReleases](lib/PowerShellReleases.md). Performs bounded HTTPS reads without retries or certificate bypasses. WhatIf returns before import and network. The source archive, about 13 MiB, is downloaded into memory to be hashed and is never written; no binary or container layer is downloaded.

## Critical review and verdict

`scripts/Test-PowerShellReleaseAvailability.ps1:1` provides a reproducible source inventory, not execution qualification. HEAD availability and published checksums do not verify archive bytes; host preparation verifies downloaded bytes, and native tests establish execution. The missing musl ARM64 GA archive remains explicit in the report.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [PowerShellReleases.psm1](lib/PowerShellReleases.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks official PowerShell GA and next-preview archives, and hashes the stable source archive; it changes no lock.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
