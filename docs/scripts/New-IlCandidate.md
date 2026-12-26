# New-IlCandidate.ps1

<!-- script-source:begin -->
Source file: [`New-IlCandidate.ps1`](../../scripts/New-IlCandidate.ps1)
<!-- script-source:end -->

## Purpose and usage

Creates a separate Core module whose engine slot for one RID is IL, the candidate of the cold-start comparison with the default ReadyToRun build.

```powershell
$candidate=./scripts/New-IlCandidate.ps1 -CandidateRoot <new-owned-directory> -RuntimeIdentifier linux-arm64
```

WorkspaceRoot defaults to the repository root and must hold a current ReadyToRun build for the RID, as `Build-Workspace.ps1` makes by default. CandidateRoot defaults to the temporary quietly-il-candidate path and must not already exist. RuntimeIdentifier defaults to the actual host RID, including musl/ARM64. Configuration defaults to Release. The result is the candidate module manifest path.

## Dependencies and side effects

The workspace is the baseline and stays unchanged. The script verifies the build manifests of its portable engine and of its RID slot, then copies the Core module at its relative workspace path. In the copy it moves the precompiled slot of the RID to `replaced-readytorun-slot` beside the module, puts an IL slot in its place and removes the RID from `ReadyToRunTargets`: the loader then takes the portable IL engine, as in a build without ReadyToRun. The slots of the other RIDs are the same on both sides.

- By default it copies `global.json`, `Directory.Build.props` and `Directory.Packages.props`, then publishes the slot with `-p:PublishReadyToRun=false` in the copy. It needs the pinned SDK and runtime packs.
- `-SharedBuild` takes the slot from `artifacts/ci-build-baseline/<rid>`, which the shared build artifact of a CI run installs, and compiles nothing.

Errors: `IlCandidateUnsafeDestination`, `IlCandidateDestinationExists`, `IlCandidateBaselineNotReadyToRun` (the workspace slot is IL, not routed, or of another RID or configuration), `IlCandidateSharedBuildInvalid`, `IlCandidateManifestMissing`, and the build manifest errors of [SourceIdentity](lib/SourceIdentity.md), such as `StaleBuild`. Both builds are checked before the destination is created.

## Critical review

- Existing destinations and workspace overlap are rejected rather than recursively deleting arbitrary paths ([New-IlCandidate.ps1:52](../../scripts/New-IlCandidate.ps1#L52)). Choose a fresh owned destination for each attempt.
- Each RID-specific receipt records the architecture and the ReadyToRun format. The hosted footprint measures the selected engine; whole-package footprint includes unused binaries.
- `artifacts/ci-build-baseline` keeps the name that the shared build gives to its IL publications, although they are now the candidate side.
- `test/scripts/integration/entrypoints/ReadyToRunColdStart.Tests.ps1` runs a copy of the script with stubbed build helpers: the compiled and the shared IL slot, an unchanged baseline, each refusal and the preview.
- Compilation and architecture checks do not establish a speedup. The A/A noise floor and A/B results remain informational on shared runners.

## Verdict

Dedicated experiment input. Production builds use Build-Workspace.ps1 instead.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [Common.psm1](lib/Common.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Builds an IL copy of Quietly to compare with the precompiled default build in cold-start A/B profiling.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/New-IlCandidate.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
