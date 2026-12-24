# Invoke-ContainerColdStartWorker.ps1

<!-- script-source:begin -->
Source file: [`Invoke-ContainerColdStartWorker.ps1`](../../scripts/Invoke-ContainerColdStartWorker.ps1)
<!-- script-source:end -->

The worker preserves the baseline module's checkout-relative path when staging it. It passes the same path under `/workspace` to the guest, including `src/Core/src/` in the grouped checkout.

Runtime selection follows the [shared environment contract](../ci/environment.md): explicit argument, checkout dotenv key, then Podman-first application discovery on Windows and Linux. Initialize-CiEnvironment.ps1 generates deterministic Local/GitHub presets.

## Purpose and usage

Stages built baseline and candidate modules and runs Invoke-ColdStartGate.ps1 in an owned networkless container.
Pass `-SkipAaControl` to measure paired A/B directly, as ReadyToRun CI does by default.

```powershell
./scripts/Invoke-ContainerColdStartWorker.ps1 -WorkspaceRoot <root> -RunDirectory <owned-directory> -Image <local-id> -Platform alpine -CandidateModule <manifest> -ExpectedRuntimeIdentifier linux-musl-arm64 -ContainerRuntime docker
```

WorkspaceRoot, RunDirectory, Image, Platform and CandidateModule are required. CandidateLabel defaults to il and BaselineLabel to readytorun; ExpectedRuntimeIdentifier verifies the guest target. ContainerRuntime accepts Docker/Podman; empty reads checkout `.env`, then discovers Podman before Docker on Windows and Linux using Get-Command. GitHub explicitly selects Docker on native Ubuntu CPU runners and calls this worker without Watch-Tests or an extra launcher PowerShell process.

## Dependencies and side effects

Requires Common.ps1, the selected existing engine, a prepared platform image and candidate. Creates an owned container with no network and no pull, copies the current scripts/binaries, polls status, retrieves reports and removes the owned container in finally. Saves state/summary and bounded crash diagnostics. The guest deadline is 900 seconds; the workflow job has an outer deadline. No image publication or test-suite dispatch.

## Critical review

- `scripts/Invoke-ContainerColdStartWorker.ps1:44` selects the engine consistently for inspect/create/copy/start/logs/cleanup. Podman is not a GitHub prerequisite.
- Architecture is checked from retained guest reports. A nonzero guest exit in direct mode fails the worker,
  even if a report exists. A clean exit requires a report.
- The worker is specific to the informational A/B benchmark, not an alternative functional CI. Its manual workflow has no dependency edge into develop qualification/publication.
- Actual manual multi-platform benchmark execution remains distinct from tested command adapters and the real Docker functional import smoke.

## Verdict

Shared local/GitHub cold-start transport with explicit engine selection. Measurement results never gate develop delivery.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [Common.psm1](lib/Common.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Stages the ReadyToRun baseline and an IL candidate module into a private, networkless container and runs Invoke-ColdStartGate.ps1 as the guest entrypoint, then retrieves artifacts/coldstart back to the host.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/Invoke-ContainerColdStartWorker.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
