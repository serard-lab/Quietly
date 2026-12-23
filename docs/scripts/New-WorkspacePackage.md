# New-WorkspacePackage.ps1

<!-- script-source:begin -->
Source file: [`New-WorkspacePackage.ps1`](../../scripts/New-WorkspacePackage.ps1)
<!-- script-source:end -->

Selected packages and their transitive RequiredModules determine which declared build outputs must validate. No Git parser path is hard-coded. Module Core validates Core only; Git validates Git and Core. Unknown modules fail before output creation. Core-containing packages retain all six engine RID checks; RequireReadyToRun requires the ReadyToRun net11.0 engine for all six RIDs. scripts/New-WorkspacePackage.ps1:22 and Get-QuietWorkspaceBuildSelection own this boundary; inert discovery and the Git-absent distribution regression verify it.

## Purpose and usage

Stages and archives independently versioned modules after verifying their compiled payloads. The optional Module array selects exact source project names discovered from inert manifests; omitted projects are not archived. With no selection, all discovered projects retain the existing distribution behavior.

```powershell
./scripts/New-WorkspacePackage.ps1 -OutputDirectory <new-directory> -RequireReadyToRun
```

`WorkspaceRoot` defaults to the repository root. `OutputDirectory` must be new. `RequireReadyToRun` additionally requires Release R2R publications and current portable slot declarations for all six RIDs, for the net11.0 engine and for every shipped library distribution of the selected modules, such as the Git parser slots `lib/parser/net11.0/<rid>`; a test runner is not checked. Without it, ordinary local IL package preparation remains supported.

## Dependencies and side effects

Uses Common, AgentDocuments and runtime/build manifests. Captures current source identity on demand instead of reading a committed workspace snapshot. Copies staged module files, production agent documents, SHA-256 manifests and deterministic ZIPs into the new output directory. Package manifests record the available Git revision/tree, dirty state, actual project source hash and packaged file hashes. Compiled payloads are copied recursively, including RID-specific net11.0 slots. No compilation, network access or registry publication.

## Critical review

- `scripts/New-WorkspacePackage.ps1:26` checks every requested R2R distribution before creating output. Missing slots, false receipts, wrong RIDs/configurations or invalid binaries block packaging.
- Internal module ZIPs are not the public Gallery identity. New-QuietGalleryPackage.ps1 stages the public Quietly module separately.
- Existing stale generated directories may remain in the checkout; portable manifests control active slot selection. Packaging does not silently rebuild or repair stale outputs.

## Verdict

GitHub release preparation uses RequireReadyToRun; a local ordinary package does not imply full release qualification.
`test/scripts/integration/entrypoints/WorkspacePackage.Tests.ps1` packages the built checkout and compares each manifest with the source identity.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [AgentDocuments.psm1](lib/AgentDocuments.md), [Common.psm1](lib/Common.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Packages discovered, independently versioned source/test modules with source evidence; never publishes them.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/New-WorkspacePackage.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
