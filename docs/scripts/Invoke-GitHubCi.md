# Invoke-GitHubCi.ps1

<!-- script-source:begin -->
Source file: [`Invoke-GitHubCi.ps1`](../../scripts/Invoke-GitHubCi.ps1)
<!-- script-source:end -->

WorkspaceRoot and explicit RunDirectory values are normalized against the caller location before any worker runs. Every suite build is native-RID-only. GitHub rejects Partial or Incomplete suite summaries even when their terminal state says Success.

## Scoped CI execution

Builds the selected suite dependency closure and only the expected native RID when a build is requested; GitHub-only/headless restrictions, native RID checks and complete-run evidence requirements remain.

Ordinary companion and All invocations validate the complete case catalogue and inert manifest scheduling declarations before build/test effects. The same plan and bounded isolated batches are consumed by the owning runner on runners, job containers and Docker fallback. Each case child reuses the built checkout/image and receives one internal slot, private configuration/database/reports and the selected host/RID/TTY expectations. No extra image build/pull is introduced. See [classification and concurrency](../README-test-classification-and-concurrency.md).

GitHub-only entry point for the existing companion suites. It requires `GITHUB_ACTIONS=true` and
executes `Invoke-TestWorker.ps1` directly in the current PowerShell process, whether the job runs on
a native Windows runner or inside a Linux job container. It starts no desktop monitor or local
supervision process. Existing test/native fixtures may still create their own required processes.

Standard WhatIf/Confirm support guards the build/test orchestration before any artifact directory,
build, profiling preparation or container starts. WhatIf still requires the GitHub context and a valid
suite; `test/scripts/integration/entrypoints/Invoke-GitHubCi.Tests.ps1` verifies the preview starts no worker.

```powershell
./scripts/Invoke-GitHubCi.ps1 -Suite Core -SkipBuild -SkipTty -ExpectedRuntimeIdentifier linux-x64
```

Optional `-Image <verified-local-ID> -Platform debian|alpine` selects Docker fallback. It uses the
shared container transport with `docker`, stages the checked-out sources/binaries and invokes this
same GitHub entry inside the networkless container. It never builds/publishes an image or calls the
local desktop launcher. `-TimeoutSeconds` bounds this fallback guest; GitHub step/job timeouts bound
direct execution.

```mermaid
flowchart LR
    A[GitHub step] --> I{Image parameter supplied?}
    I -- No --> W[Shared test worker in the current process]
    I -- Yes --> D[Shared Docker transport]
    D --> C[Networkless container]
    C --> E[Same GitHub entry without Image]
    E --> W
    W --> R[Saved terminal report and direct CI logging]
```

`-WorkspaceRoot` defaults to the repository containing the script. `-RunDirectory` defaults to a
new directory under `artifacts/tests`. `-ExpectedRuntimeIdentifier` validates the selected host and
engine. `-SkipTty` explicitly excludes terminal campaigns. `-Platform` is required with `-Image`.
The fallback `-TimeoutSeconds` default is 1800 seconds; it does not override GitHub's job deadline.
`-MaxConcurrency` accepts `1..32`, defaults to `min(4, processor count)`, and is forwarded through both direct and fallback-container execution to bound parallel-safe internal test campaigns.

`-Profiler`, prepared profiler paths, `-RunDirectory`, `-SkipBuild` and the dynamic `-Suite` contract
retain the shared worker semantics. Reports remain under `artifacts/tests` or the explicitly selected
run directory. Failure prints the terminal state and bounded failed cases before returning an error.
The prepared profiler paths are supplied as `-ProfilerModulePath` and `-ClrProfilerPath`; this entry
does not install those tools implicitly. `-SkipBuild` is passed after the workflow's explicit
`Build-Workspace.ps1 -Configuration Release -ReadyToRun -ReadyToRunRuntimeIdentifier <tested-rid>` step.
Without `-SkipBuild`, this GitHub-only entry also builds Release ReadyToRun for the expected RID
(or the actual host RID when omitted). The package job separately precompiles all release RIDs.

Local development uses `Invoke-WorkspaceCi.ps1` or `Invoke-ContainerCi.ps1`. The companion
`Invoke-GitHubCiSmoke.ps1` supplies the normal local monitoring window while testing the GitHub entry
inside an existing Docker toolchain image; it does not claim hosted Windows/ARM qualification.

## Critical review and verdict

- `scripts/Invoke-GitHubCi.ps1:45` requires the GitHub context, and `:47` guards every effect with `ShouldProcess`.
- `scripts/Invoke-GitHubCi.ps1:74` rejects any Partial or Incomplete suite summary. No suite returns partial evidence through this entry: the script mutation runs through [Invoke-ScriptsMutation.ps1](Invoke-ScriptsMutation.md), whose batches are joined by [Assert-ScriptMutationShards.ps1](Assert-ScriptMutationShards.md).
- Host/RID checks, failure-state checks and the requirement of a complete product qualification remain active.
<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [Common.psm1](lib/Common.md), [WorkspaceProjects.psm1](lib/WorkspaceProjects.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: GitHub-only test entry point; executes directly in the selected runner or job container.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/Invoke-GitHubCi.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
