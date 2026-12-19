# Get-QuietReleasePlan.psm1

<!-- script-source:begin -->
Source file: [`lib/Get-QuietReleasePlan.psm1`](../../../scripts/lib/Get-QuietReleasePlan.psm1)
<!-- script-source:end -->

Implements [Get-QuietReleasePlan.ps1](../Get-QuietReleasePlan.md). Exports only "Invoke-QuietScriptGetQuietReleasePlan". Imported without name checking; import defines the command without running the operation.

# Get-QuietReleasePlan.ps1

`-ReadBatch -Revision <sha>` reads the triggering annotated tag, validates its optional `QuietCli-Release-Batch` JSON line, and verifies every batch tag's peeled commit on origin. It emits `is_leader` and `release_tags` in addition to the existing outputs. Only the first dependency-ordered member qualifies/publishes; followers finish after planning. Ordinary manual tags without a batch remain independent single releases. Missing/foreign remote refs fail before qualification. WhatIf makes no Git/network probe or output write.

## Purpose and usage

Resolve an explicit release tag against its owning manifest before starting release qualification or publishing prepared bytes.

```powershell
./scripts/Get-QuietReleasePlan.ps1 -Tag Quietly/v0.2.0-preview
./scripts/Get-QuietReleasePlan.ps1 -Tag Quietly/v0.2.0-preview -OutputPath ./outputs.txt -WhatIf
```

`-WorkspaceRoot` selects the source checkout. `-OutputPath` appends UTF-8/LF module, component and version outputs after dynamic business-target/version validation. Core and Git are enabled by metadata; Vagrant is disabled. WhatIf validates without writing. This script never tags, pushes, builds or publishes.

## Dependencies and effects

Imports [GalleryRelease](../lib/GalleryRelease.md), which reads only the selected manifest through `Import-PowerShellDataFile`. No engine, native executable, dependency restoration or network request is needed. Output values come from a strict tag grammar; no unvalidated input is emitted as workflow commands.

## Findings and verdict

`scripts/Get-QuietReleasePlan.ps1` delegates policy to one shared resolver and guards its optional append with ShouldProcess. Exact version mismatches and disabled companion publication fail before outputs are written. The CI optimization companion case checks malformed tags, independently versioned manifests, output bytes and no-write preview. Core and Git have package preparation and validation paths; Vagrant remains disabled. This establishes local policy behavior, not hosted publication, environment tag permissions or the existence of the Gallery secret.



Shared helper imports reuse loaded modules and preserve caller command visibility across repeated invocations.

`test/scripts/unit/lib/Get-QuietReleasePlan.Tests.ps1` tests the export directly, offline. It doubles the GalleryRelease resolvers, and the Git process runner feeds the real output callback. It covers the plain plan, appended UTF-8/LF outputs and relative output paths, a preview without writes or Git access, revision validation, the exact `for-each-ref` and `ls-remote` vectors, leader outputs, peeled-tag preference, missing or misplaced batch members, Git failure and the 64 KiB metadata limit.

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

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
