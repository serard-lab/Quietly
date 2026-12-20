# Remove-DevelopmentWorkstationRun.ps1

<!-- script-source:begin -->
Source file: [`Remove-DevelopmentWorkstationRun.ps1`](../../scripts/Remove-DevelopmentWorkstationRun.ps1)
<!-- script-source:end -->

## Purpose

Garbage-collects expired, registered "workstation smoke run" directories (and the disposable Podman resources they own) that other scripts in this ecosystem create during local, interactive development/testing — without ever touching active, foreign, unmanaged, or unverifiable runs, and without touching real product installations under `LocalAppData`/`~/.local/share` (explicitly out of scope per its own `.DESCRIPTION`, line 9). It solves the housekeeping problem of disk/container cruft accumulating from repeated local smoke-test runs. It is a standalone maintenance entry point; no other script in `scripts/` was found to call it, implying it is meant to be run manually (or on a schedule) by a developer or CI housekeeping job, consistent with its `ConfirmImpact='High'` destructive classification.

## Usage

| Parameter | Type | Mandatory | Default |
|---|---|---|---|
| `WorkspaceRoot` | `string` | No | `Split-Path $PSScriptRoot -Parent` |
| `RetentionDays` | `int` (`ValidateRange(0,3650)`) | No | `7` |
| `KeepLatest` | `int` (`ValidateRange(0,1000)`) | No | `3` |
| `ActiveGraceMinutes` | `int` (`ValidateRange(0,1440)`) | No | `15` |

Supports `-WhatIf`/`-Confirm` (`SupportsShouldProcess`, `ConfirmImpact='High'`); `-WhatIf` performs no removal (stated explicitly in `.DESCRIPTION`, line 7).

```powershell
# Preview what would be removed
./scripts/Remove-DevelopmentWorkstationRun.ps1 -WhatIf

# Actually clean up, keeping the 5 most recent runs regardless of age
./scripts/Remove-DevelopmentWorkstationRun.ps1 -KeepLatest 5
```

## Dependencies

- Imports `lib/ReportPaths.psm1` (line 23) — supplies `Get-QuietReportRoot` (used line 25).
- `Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkstationResources.psm1'))` (line 24) — supplies `Get-WorkstationCleanupDecision`, `Test-WorkstationDirectoryBoundary`, `Test-WorkstationPodmanIdentity`, and `Remove-WorkstationOwnedResource`, all of which carry the real business logic this script orchestrates.
- Shells out indirectly through `Remove-WorkstationOwnedResource` (presumably to Podman, given `Test-WorkstationPodmanIdentity`), though the native calls themselves live in the `.psm1`, not in this file.
- Opens an `IO.FileStream` on each run's `run.lease` file and acquires its byte-range lock. Producers hold the same lock for their lifetime. This works on Unix, where file-sharing flags alone do not reject a competing writer; `FileShare.Delete` still permits owned cleanup on Windows.
- Assumes the workstation-run directory layout and `receipt`/`run.lease` conventions produced elsewhere in the ecosystem (not shown in this file) are already in place; this script is purely a consumer/cleaner of that convention, not its producer.

## Side effects

- For each candidate run directory, emits one `[pscustomobject]` status row per iteration (`Retained`, `Protected`, `Eligible`, or `Removed`) — a read/report-only effect.
- When a run is judged `Inactive` and not protected by any boundary/lease/resource check, and `-WhatIf` is not set and the user confirms: calls `Remove-WorkstationOwnedResource` for real (line 48, without `-Preview`) to release owned Podman resources, then recursively deletes the run directory (`Remove-Item -Recurse -Force -Confirm:$false`, line 52) — the only filesystem deletion in the script, and it is explicitly gated by `$PSCmdlet.ShouldProcess` (line 47) beforehand.
- Disposes the lease `FileStream` in a `finally` (line 55) regardless of outcome.

## Findings

- The function re-validates `Test-WorkstationDirectoryBoundary` a second time (line 51) immediately before the actual `Remove-Item -Recurse -Force` (line 52), after having already checked it once earlier (line 35) — an explicit, deliberate TOCTOU (time-of-check-to-time-of-use) mitigation given that resource release (lines 48-50) runs in between and could theoretically change state. This is good defensive design against a narrow race window, not a bug.
- `Remove-Item -Confirm:$false` at line 52 **suppresses PowerShell's own built-in destructive-action confirmation prompt** on top of the script's own `$PSCmdlet.ShouldProcess` gate at line 46. This is intentional and correct here — the script already obtained its own `ShouldProcess` confirmation one level up, so suppressing the cmdlet's redundant second prompt avoids double-prompting — but it is worth a reviewer's attention since `-Confirm:$false` can look alarming out of context; it is safe only because it is reached exclusively through the already-gated branch.
- The producer and cleaner both acquire the same byte-range lease. The workstation smoke runner creates and holds it; cleanup protects the run when it cannot acquire it, then releases its own handle in `finally`.
- No `.PARAMETER` doc is given for the implicit `-WhatIf`/`-Confirm` common parameters, but that's standard and not expected to be documented explicitly.
- No hardcoded paths needing parameterization were found; `WorkspaceRoot`, `RetentionDays`, `KeepLatest`, and `ActiveGraceMinutes` already cover the tunable surface, and defaults are sensible.
- Tests: [`unit/lib/WorkstationResources.Tests.ps1`](../../test/scripts/unit/lib/WorkstationResources.Tests.ps1) covers the decision, boundary (including 256 generated prefix-sharing siblings), malformed receipts and Podman identity logic. [`integration/entrypoints/Remove-DevelopmentWorkstationRun.Tests.ps1`](../../test/scripts/integration/entrypoints/Remove-DevelopmentWorkstationRun.Tests.ps1) runs this script in a child process on an owned inactive run in a disposable report root: it is `Protected` while another process holds `run.lease`, `Eligible` and untouched under `-WhatIf`, then `Removed`. Both moved from the Tooling companion.
- CONVENTION: dense single-line statements again appear here (e.g. line 31-35 compress multi-step logic onto very few lines), consistent with the style already flagged for sibling scripts; no functional defect, but it reduces readability for a script explicitly marked `ConfirmImpact='High'` where careful human review matters most.

## Verdict

Fit for purpose; this is one of the more carefully engineered scripts in the batch, with deliberate TOCTOU mitigation and conservative, multi-layered protection checks (boundary, lease, Podman identity) before any deletion. The one improvement worth prioritizing is documentation: cross-reference the `run.lease` producer/consumer protocol in a comment here so the safety argument doesn't require reading `WorkstationResources.psm1` in full to verify.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [ReportPaths.psm1](lib/ReportPaths.md), [WorkstationResources.psm1](lib/WorkstationResources.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Reports and cleans expired, registered workstation smoke runs and their labelled disposable resources.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
