# Get-QuietReleasePlan.psm1

<!-- script-source:begin -->
Source file: [`lib/Get-QuietReleasePlan.psm1`](../../../scripts/lib/Get-QuietReleasePlan.psm1)
<!-- script-source:end -->

Implements [Get-QuietReleasePlan.ps1](../Get-QuietReleasePlan.md). Exports only "Invoke-QuietScriptGetQuietReleasePlan". Imported without name checking; import defines the command without running the operation.

# Get-QuietReleasePlan.ps1

`-ReadBatch -Revision <sha>` reads the triggering annotated tag, validates its optional `Quietly-Release-Batch` JSON line, and verifies every batch tag's peeled commit on origin. It emits `is_leader` and `release_tags` in addition to the existing outputs. Only the first dependency-ordered member qualifies/publishes; followers finish after planning. Ordinary manual tags without a batch remain independent single releases. Missing/foreign remote refs fail before qualification. WhatIf makes no Git/network probe or output write.

`-DeliveryBranch <branch>`, used with `-ReadBatch`, requires the revision on that branch of origin. After the remote tag check it runs `git fetch --no-tags --quiet origin +refs/heads/<branch>:refs/remotes/origin/<branch>`, then `git rev-list --max-count=1 <revision> ^refs/remotes/origin/<branch> --`: any commit listed is outside the branch, and the plan stops with `ReleaseRevisionNotOnDeliveryBranch` before it writes an output. The fetch updates that one remote-tracking ref and nothing else. It serves a shallow checkout that holds the tagged commit alone, which is what a tag workflow starts from. A missing branch or a failed fetch stops with `ReleaseMetadataUnavailable`. The name must be a plain branch name: any other name, the empty one included, stops with `ReleaseDeliveryBranchInvalid` before the plan, Git or a preview. The function checks it in its body, not with a parameter attribute, so that the script mutation judges the pattern. `-DeliveryBranch` without `-ReadBatch` stops with `ReleaseDeliveryBranchRequiresReadBatch`. `release-tags.yml` passes `develop`.

## Purpose and usage

Resolve an explicit release tag against its owning manifest before starting release qualification or publishing prepared bytes.

```powershell
./scripts/Get-QuietReleasePlan.ps1 -Tag Quietly/v0.2.0-preview
./scripts/Get-QuietReleasePlan.ps1 -Tag Quietly/v0.2.0-preview -OutputPath ./outputs.txt -WhatIf
./scripts/Get-QuietReleasePlan.ps1 -Tag Quietly/v0.2.0-preview -ReadBatch -Revision <sha> -DeliveryBranch develop
```

`-WorkspaceRoot` selects the source checkout. `-OutputPath` appends UTF-8/LF module, component and version outputs after dynamic business-target/version validation. Core and Git are enabled by metadata; Vagrant is disabled. WhatIf validates without writing. This script never tags, pushes, builds or publishes.

## Dependencies and effects

Imports [GalleryRelease](../lib/GalleryRelease.md), which reads only the selected manifest through `Import-PowerShellDataFile`. No engine, dependency restoration or network request is needed for the plain plan; `-ReadBatch` runs `git` and reads origin, and `-DeliveryBranch` fetches one branch from it. Output values come from a strict tag grammar; no unvalidated input is emitted as workflow commands.

## Findings and verdict

`scripts/Get-QuietReleasePlan.ps1` delegates policy to one shared resolver and guards its optional append with ShouldProcess. Exact version mismatches and disabled companion publication fail before outputs are written. The CI optimization companion case checks malformed tags, independently versioned manifests, output bytes and no-write preview. Core and Git have package preparation and validation paths; Vagrant remains disabled. This establishes local policy behavior, not hosted publication, environment tag permissions or the existence of the Gallery secret.



Shared helper imports reuse loaded modules and preserve caller command visibility across repeated invocations.

`test/scripts/unit/lib/Get-QuietReleasePlan.Tests.ps1` tests the export directly, offline. It doubles the GalleryRelease resolvers, and the Git process runner feeds the real output callback. It covers the plain plan, appended UTF-8/LF outputs and relative output paths, a preview without writes or Git access, revision validation, the exact `for-each-ref` and `ls-remote` vectors, leader outputs, peeled-tag preference, missing or misplaced batch members, Git failure and the 64 KiB metadata limit. For the delivery branch it covers the exact `fetch` and `rev-list` vectors, a contained and an outside revision, the order after the remote tag check, a failed fetch or listing, the preview without Git access, the name validation (with a batch read, without one and under WhatIf) and the refusal without `-ReadBatch`. Two cases call the plan without `-WorkspaceRoot` and require the checkout that holds the library. `test/scripts/integration/lib/ReleaseTags.Tests.ps1` runs the entry point in a child pwsh against a bare remote, from a depth-1 checkout of the tag: contained, never merged, on another line, and no such branch.

<!-- script-contract:begin -->
## Execution contract

Purpose: Validates a module-specific publication tag and optionally writes bounded GitHub job outputs.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/Get-QuietReleasePlan.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
