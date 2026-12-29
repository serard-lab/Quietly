# Invoke-TestWorker.ps1

The dedicated companion profile job selects its suite through `QUIETLY_PROFILE_COMPANION`. The worker runs that suite's PowerShell assertions in-process during collection and saves its trace under `profiling/`. GitHub schedules the optional profile pass separately from mutation and ordinary qualification.

<!-- script-source:begin -->
Source file: [`Invoke-TestWorker.ps1`](../../scripts/Invoke-TestWorker.ps1)
<!-- script-source:end -->

## Purpose and entry points

Executes the selected test scope, verifies identities and always saves progress/terminal reports. Local Invoke-WorkspaceCi starts it in a background process with a visible monitor; Invoke-GitHubCi calls it directly in the selected runner/job-container PowerShell. GitHub Docker fallback invokes that same entry inside the guest. This worker starts no desktop monitor itself.

Suite is dynamically discovered, default All. WorkspaceRoot and RunDirectory are mandatory. Normal callers use the documented launchers, which own build/monitor/deadline behavior. ExpectedRuntimeIdentifier, SkipTty, profiling paths, Case/StopOnFirstFailure and MaxConcurrency preserve their shared contracts. Case filters/stops remain partial/incomplete evidence; GitHub qualification rejects them.

## Catalogue and scheduling

Owning .psm1/manifest declarations supply cases, classification and execution policy for Core, Git and Vagrant. The worker imports Core.Tests explicitly with DisableNameChecking before consumers whose RequiredModules need it, then imports the owning runner. This avoids repeated verb warnings without globally suppressing other warnings.

All requires complete successful Core and integration evidence before at most two independent companion suite workers share the prepared checkout/image. WorkerBudget divides the caller's concurrency across admitted suites; their own manifest caps still apply. Core timing finishes before fan-out. Ordered/Exclusive barriers and adjacent IsolatedProcess batches remain the owner's responsibility.

Internal CaseWorker requires one ordinary declared suite, an exact case filter, one internal slot and no profiler. It cannot recursively launch All/tooling fan-out. Each child has private configuration, SQLite, Recall root and reports. A parent can accept its exact requested partial child, then aggregate a complete catalogue; this does not waive product qualification completeness.

```mermaid
flowchart TD
    ENTRY[Shared worker] --> ID[Verify source, host and binary identity]
    ID --> S{Scope}
    S -- All --> CORE[Complete Core and integration evidence]
    CORE --> FAN[Bounded companion suite processes]
    S -- Ordinary suite --> OWN[Owning declared runner and case scheduler]
    FAN --> FIN[Source-drift checks and saved terminal summary]
    OWN --> FIN
```

A failed case of Core, Git, Vagrant or another declared companion prints `✗ <case>: <message>` as soon as it fails. The launcher's terminal and the monitor show the line, and `worker.stdout.log` keeps it, so the cause is known before the suite ends. `status.json` still holds the counters only, and the suite report remains the complete evidence. The other focused suites report their failures at the end.

## Focused tooling and evidence

The repository automation is no longer a suite of this worker: the assertions of the former Tooling, Distribution and WorkspaceLayout catalogues, like those of the run-profile tooling, are Pester tests under `test/scripts`, run by [Invoke-ScriptsTests.ps1](Invoke-ScriptsTests.md) and judged by [Invoke-ScriptsMutation.ps1](Invoke-ScriptsMutation.md).

DotNet delegates to its selected readiness/provisioning/layout/locks scope without a product engine. Other focused suites keep their own helper contracts. Profiler supports Core/All/Integration and runs an instrumented pass separately from ordinary timing samples.

## Dependencies, effects and review

Uses Common, WorkspaceProjects, TestConfiguration, the owning test modules and shared scheduling helpers. It can initialize private test configuration, import product modules as subjects, start owned children and mutate temporary fixtures through tests. It prefers a matching already-installed private SDK and restores process PATH/DOTNET_ROOT afterward. WhatIf returns before execution effects.

`scripts/Invoke-TestWorker.ps1:71` saves initial source identity; finalization verifies source drift and actual engine RID, saves summary/status even on failure, and stops the engine for product scopes. Failed Core assertions remain the primary diagnostic before integration evidence is asserted. GitHub prints classified case names/states and actual cumulative counters. Reports include source identities, runtime/architecture and explicit exclusions; a terminal Success alone does not imply complete qualification. Cleanup exceptions from Stop-QuietEngine are currently swallowed, a remaining diagnostic limitation.




<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [CiCompanionWorkers.psm1](lib/CiCompanionWorkers.md), [Common.psm1](lib/Common.md), [ReportStreaming.psm1](lib/ReportStreaming.md), [TestConfiguration.psm1](lib/TestConfiguration.md), [WorkspaceProjects.psm1](lib/WorkspaceProjects.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Background worker for the companion suites; always persists a terminal report.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
Core test preloading resolves the selected manifest through the layout catalogue, including isolated legacy fixtures.
CompanionSmoke verifies source identity without importing the Core module first; it runs over the companions the caller names.
## Grouped workspace contract

Reviewed source: scripts/Invoke-TestWorker.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
