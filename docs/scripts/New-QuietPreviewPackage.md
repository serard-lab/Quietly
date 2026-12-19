# New-QuietPreviewPackage.ps1

<!-- script-source:begin -->
Source file: [`New-QuietPreviewPackage.ps1`](../../scripts/New-QuietPreviewPackage.ps1)
<!-- script-source:end -->

## Purpose and usage

Prepares a uniquely versioned, Core-only preview without publishing. The public identity remains Quietly, inferred from its .psm1 and matching manifest; staging does not rename it to QuietCli. Numbered release previews (preview1, preview2, ...) belong to New-QuietPreviewTag.ps1 -Version -NextPreview; this artifact-only helper retains its run/attempt labels.

```powershell
./scripts/New-QuietPreviewPackage.ps1 -OutputDirectory <new-directory> -BuildNumber 42 -Attempt 1 -RequireReadyToRun
```

WorkspaceRoot defaults to the repository root. BuildNumber defaults to GITHUB_RUN_NUMBER; Attempt defaults to GITHUB_RUN_ATTEMPT or 1. QualifiedRevision, when supplied, must equal the checked-out HEAD and requires a clean checkout. This validates the qualified source snapshot, never the later develop branch head. RequireReadyToRun forwards the twelve-publication requirement to Gallery preparation.

## Dependencies and side effects

Uses Common.ps1, lib/Gallery.psm1, New-QuietGalleryPackage.ps1 and Publish-QuietGallery.ps1 -ValidateOnly. Writes staged files, nupkg, package-set.json and preview.json. Source versions and GUIDs remain unchanged. No key, publication or remote branch query.

## Critical review

- `scripts/New-QuietPreviewPackage.ps1:48` propagates RequireReadyToRun. `test/scripts/unit/lib/Gallery.Tests.ps1` covers version examples and malformed counters; `test/scripts/integration/entrypoints/GalleryPackaging.Tests.ps1` covers refusals before packaging, unchanged source manifests, installation and publication against doubles.
- The version suffix is `preview{run:D8}a{attempt:D4}`, with an alphanumeric Gallery prerelease label. Each qualified checkpoint may publish even after develop advances.
- A dirty developer checkout must omit QualifiedRevision for local fixtures; it cannot claim clean hosted qualification.

## Verdict

GitHub creates an immutable, uniquely versioned R2R preview artifact. Publication validates that checkpoint and those bytes independently.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [Common.psm1](lib/Common.md), [Gallery.psm1](lib/Gallery.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Prepares and validates uniquely versioned Core-only preview packages without publishing or editing source manifests.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/New-QuietPreviewPackage.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
