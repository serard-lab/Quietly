# Test-DotNetReadiness.ps1

<!-- script-source:begin -->
Source file: [`Test-DotNetReadiness.ps1`](../../scripts/Test-DotNetReadiness.ps1)
<!-- script-source:end -->

## Purpose

Observe SDK release/archive publication, MCR platforms and local SDK/runtime readiness.
[Complete guide](../README-dotnet-and-global-dot-json.md#check-the-current-situation).

## Usage and parameters

```powershell
$report = ./scripts/Test-DotNetReadiness.ps1 -Channel 11.0
./scripts/Test-DotNetReadiness.ps1 -Preleases -WhatIf
```

Parameters: Channel, Preleases, Rid, Platform, ImageVariant, ProjectPath, SkipLocal,
ReportPath, TimeoutSeconds, QuietCliRoot and FailIfNotReady. Defaults: stable 11.0,
current host RID, Linux amd64/arm64 and this checkout as ProjectPath. ReportPath is optional;
its parent must exist. FailIfNotReady throws after the report when full readiness is false.

## Dependencies and effects

Imports scripts/lib/DotNetReadiness.psm1. Approved probes perform read-only HTTP/native
queries; only an explicit ReportPath writes output. No SDK install, daemon startup or
source migration occurs. WhatIf returns before probes or report writing.

## Findings

- scripts/Test-DotNetReadiness.ps1:52 guards the full operation; native queries use
  scripts/lib/DotNetReadiness.psm1:170 and the independent Ci.Process helper.
- HTTP/TLS failures remain Unknown. A successful manifest does not prove an image pull/run.
- Archive HEAD checks prove URL availability only; installation separately verifies bytes.
- This does not replace Test-SdkReadiness.ps1's Crossgen2 publication feasibility matrix.

## Verdict

A bounded structured availability report, not application or release qualification.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [DotNetReadiness.psm1](lib/DotNetReadiness.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks .NET SDK publication, downloads, container platforms and local readiness.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
