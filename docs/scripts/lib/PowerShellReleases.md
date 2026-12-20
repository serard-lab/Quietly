# PowerShellReleases.psm1

<!-- script-source:begin -->
Source file: [`lib/PowerShellReleases.psm1`](../../../scripts/lib/PowerShellReleases.psm1)
<!-- script-source:end -->

## Purpose and exports

This module verifies PowerShell releases and resources, and plans the locks, for any engine. Importing it only declares functions and sets strict mode.

| Function | Responsibility |
| --- | --- |
| Get-QuietPowerShellReleaseResources | Resolve the Microsoft GA, a newer published preview or the pending next tag. Probe the native archives and the matching SMA NuGet package. Download the GA source archive and compute its SHA-512. |
| New-QuietPowerShellResourcePlan | Pure validation that proposes the host lock and the image lock (schema 3). Every Linux image takes its RID's archive; linux-musl-arm64 builds from source while no archive exists for it. |
| Update-QuietPowerShellCiLock | Guard the audit and the update, support PlanOnly, and write each file atomically with a backup. |

```mermaid
flowchart TD
    M[Official release metadata] --> V[GA, published newer preview and archive digests]
    S[GA source archive] --> H[SHA-512 of the source]
    N[Matching SMA NuGet package] --> R[Validated resource plan]
    V --> R
    H --> R
    R --> E{Archive published for the RID?}
    E -- Yes --> A[Pin the archive SHA-256]
    E -- No, linux-musl-arm64 --> B[Pin the source SHA-512 beside the hand-pinned libpsl-native source]
    A --> W[Optional reviewed lock update]
    B --> W
```

## Dependencies and effects

The HTTP client allows 30 seconds and 32 MiB per request; the source archive, about 13 MiB, is the largest response. Requests go over HTTPS to the official GitHub, raw GitHub and NuGet hosts only. An HTTP failure leaves availability unknown. The source archive is hashed in memory and never written. Image preparation checks the hash of every download again.

Under WhatIf, orchestration returns before any HTTP call, import or write; PlanOnly queries but writes nothing. In the image lock, only the PowerShell fields change: `PowerShell` and `PowerShell_SHA256` for an archive, `PowerShell` and `PowerShellSource_SHA512` for a source build. The SDK, OS digest and other pins are preserved. The plan refuses a source build when `PowerShellNative` (the PowerShell-Native tag, `x.y.z`) and `PowerShellNative_SHA512` are not already pinned by hand. Once Microsoft publishes the linux-musl-arm64 archive, the plan takes it and removes the three source fields. Atomicity is per destination file. Compile-time package references and workflow documentation are separate reviewed source changes.

## Critical review and verdict

`scripts/lib/PowerShellReleases.psm1:2` separates transport, pure policy and writes. Offline tests cover:

- malformed evidence;
- independent matrix cross-products;
- preserved pins;
- the source-build pins and their removal;
- no-effect previews;
- guard mutants.

Live inventory confirms resource availability; local GA execution and hosted cross-platform qualification remain separate evidence. No absent preview hash or musl ARM64 archive is fabricated.

`Update-QuietPowerShellCiLock` and the image lock clone use JSON depth 20. The writer compares the proposed UTF-8 bytes (LF, no BOM) with the original file and skips identical content. It replaces each changed file through a unique sibling, and removes the temporary file even when the move fails. The release parser requires a label on preview and rc versions, so a labeled version can never equal the stable version.

These assertions live in `test/scripts/unit/lib/PowerShellReleases.Tests.ps1`. It also checks that [`Get-GitHubCiWindowsMatrix`](GitHubCi.md) accepts a generated host lock, with preview still opt-in. They moved there from the former Core.Tests case `CI requires GA native hosts and explicitly optional next-version preview`.

## Line endings

Its JSON output is normalized to LF through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, instead of a local `Replace` chain. `ConvertTo-Json` escapes CR inside strings, so the written bytes are unchanged.

<!-- script-contract:begin -->
## Execution contract

Purpose: Creates the bounded client for a single release metadata request.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
