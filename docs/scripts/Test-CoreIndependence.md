# Test-CoreIndependence.ps1

<!-- script-source:begin -->
Source file: [`Test-CoreIndependence.ps1`](../../scripts/Test-CoreIndependence.ps1)
<!-- script-source:end -->

Private SDK selection is shared with the normal test worker through WorkspaceProjects. The CI copy receives an explicit public Docker preset; local copies keep local Podman/Docker discovery. No private dotenv values are copied.

Builds only Core and Core.Tests for the native RID in a fresh short temporary path, deliberately excluding the real Git product directory. In a checkout it copies only the files Git lists (tracked, or untracked and not ignored), through `Get-QuietListedSourcePaths` of [SourceIdentity.psm1](lib/SourceIdentity.md): an ignored scratch tree is neither walked nor hashed. Core's pinned third-party resources (SQLite, tokenizers, YamlDotNet) are ignored by Git: the copy takes the checkout's ones, then runs its own [Restore-CoreResources.ps1](Restore-CoreResources.md), which checks each against its digest in `resources/dependencies.lock.json` and downloads only a missing or mismatched one. The source-built `quietcli-pty` files are tracked and copied with the sources. Existing Git executable fixtures remain required. The copied Git test sources are inert catalogue inputs; their parser project is never built.

`./scripts/Test-CoreIndependence.ps1 -Case '*module scaffolding*'` runs the focused local regression with the visible monitor. Omit Case for the entire Core suite. GitHub requires the complete suite. WhatIf returns before copying, building or launching processes.

The script reuses an existing checkout-local pinned SDK by temporarily setting process PATH/DOTNET_ROOT, then restores them. It installs nothing and changes no profile. NuGet restore/audit retains the build's normal network and warning policies. Sources and failed copies remain in an owned short temporary directory; evidence is copied to artifacts/core-independence. No user checkout or Git history is deleted.

Without `-BuildArtifactDirectory` the script builds Core in the copy. With it, as `ci.yml` passes `./artifacts/ci-build` when its caller supplies the shared build, the copy compiles nothing: its own `Sync-CiBuildArtifact.ps1 -Mode Import` installs the distributions the copy's catalogue declares, bound to the checkout's `HEAD` commit, and `Build-Workspace.ps1 -Suite Core -RequireVerifiedBuild` verifies them against the copy's Git-free closure and restores its packages. A Core input, import or project reference that needs the Git sources changes that closure, so the shared build is reported stale and the run fails instead of compiling. `independence.json` and the returned object record `ReusedBuild`. The script then runs the complete Core suite either way. Packaged-distribution assertions live in `test/scripts` (`integration/lib/EngineDistributions.Tests.ps1`, `integration/entrypoints/WorkspacePackage.Tests.ps1`). Local evidence uses the external report root; CI retains artifacts/core-independence.

## Critical review and verdict

scripts/Test-CoreIndependence.ps1:1 owns the isolation regression. The short staging path avoids Windows native-library path limits. Build dependency closure and ProjectReference guards prevent accidentally compiling Git. The shared-build path proves the same isolation through the verification of the copy's closure and its package restore, not through a second compilation: an MSBuild behaviour that depends on the absence of Git without changing any hashed input is the residual difference. Local filtered success establishes the generated-handler scenario only; hosted full Core evidence remains separate. No measured CI speedup is claimed.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [Common.psm1](lib/Common.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Builds Core, or installs the shared CI build of Core, in an owned source copy containing no real Git companion and runs its qualification.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
The owned source copy filters full catalogue path prefixes and preserves the grouped layout for reused binaries. The Git-absence check resolves the actual module directory rather than assuming a root-level module.
## Grouped workspace contract

Reviewed source: scripts/Test-CoreIndependence.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
