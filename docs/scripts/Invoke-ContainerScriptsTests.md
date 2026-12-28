# Invoke-ContainerScriptsTests.ps1

<!-- script-source:begin -->
Source file: [`Invoke-ContainerScriptsTests.ps1`](../../scripts/Invoke-ContainerScriptsTests.ps1)
<!-- script-source:end -->

## Purpose and usage

The automatic Alpine job uses `-CoveragePlan <file>` with `-Coverage` to stage the same coverage inputs as the native jobs. The guest independently enforces the threshold and returns its report under `guest/`.

Runs the script tests (`test/scripts`) on Linux, locally. It uses a disposable container of the official .NET SDK Alpine image whose SDK is the one pinned by `global.json`. The container receives a Git snapshot of the working tree: every file Git does not ignore, new and changed files included, without touching the checkout's index.

```powershell
pwsh -NoProfile -File scripts/Initialize-TestTools.ps1                          # once: pinned Pester, PSScriptAnalyzer and PSMutant archives
pwsh -NoProfile -File scripts/Invoke-ContainerScriptsTests.ps1 -Pull -Coverage  # first run: pull the image, full campaign with coverage
pwsh -NoProfile -File scripts/Invoke-ContainerScriptsTests.ps1 -Path unit/lib/CiImages.Tests.ps1 -Seed 61207
```

| Parameter | Meaning |
| --- | --- |
| `-Image` | Defaults to `mcr.microsoft.com/dotnet/sdk:<global.json SDK>-alpine3.24`. |
| `-Pull` | Pulls a missing image; without it the run fails with `ContainerScriptsTestsImageMissing`. |
| `-ContainerRuntime` | `podman` or `docker`; empty reads the checkout `.env`, then prefers Podman. |
| `-Kind`, `-Path`, `-Seed`, `-Coverage` | Forwarded to the guest `Invoke-ScriptsTests.ps1`; `-Path` makes the run partial. |
| `-SkipBuild` | Skips the guest `Initialize-Workspace.ps1 -Restore` and `Build-Workspace.ps1 -Suite Git`; tests that drive the built engine then fail. |
| `-BuildArtifactDirectory` | Directory of the shared CI build archive (`build.zip`, `receipt.json`) of the checkout's `HEAD` commit, as `load-ci-build` leaves it in `artifacts/ci-build`. The guest installs and verifies it instead of compiling Core and Git. Refused with `-SkipBuild`. |
| `-TimeoutSeconds` | Guest test worker deadline, 3600 by default. |
| `-ThrottleLimit` | Guest worker processes run at once; 0 (default) uses every guest processor but two. |
| `-RunDirectory` | New host run directory; defaults under the `container-scripts-tests` report root. |

It prints the build and test progress of the guest, then one summary object: state, passed, failed, coverage, image ID, snapshot tree, cleanup and run directory. It throws when the guest report is not `Success`, with the error code of the failed step, or the number of failed tests, and the run directory.

## Dependencies and side effects

Loads [ContainerScriptsTests.psm1](lib/ContainerScriptsTests.md), which owns every effect. The run directory, one owned container and, with `-Pull`, the image are its effects. The guest installs `sqlite-libs` and runs the steps as the non-root user `runner`. The container is removed at the end, and the guest has network access for the NuGet restore of the build. `-WhatIf` returns before the run directory, the engine or Git are touched.

## Critical review and verdict

`scripts/Invoke-ContainerScriptsTests.ps1:33` only orchestrates. The guest is Alpine (musl) as the non-root user `runner`, not the hosted `ubuntu-26.04` runner. Report its results as local container evidence, separately from the hosted script-tests job.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [ContainerScriptsTests.psm1](lib/ContainerScriptsTests.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Runs the script tests (test/scripts) of a Git snapshot of the checkout in a disposable Alpine .NET SDK container, to measure Linux results and coverage locally.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
