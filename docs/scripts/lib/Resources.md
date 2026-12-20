# Shared pinned-resource preparation

<!-- script-source:begin -->
Source file: [`lib/Resources.psm1`](../../../scripts/lib/Resources.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/Resources.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/Resources.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Assert-QuietResource' -Alias 'Ensure-QuietResource'
```


## Usage

Import this library, then call `Assert-QuietResource -RelativePath resources/yaml/YamlDotNet.dll -AssemblyType YamlDotNet.Serialization.DeserializerBuilder`. `Ensure-QuietResource` remains an exported compatibility alias. Import registers this in-memory alias even when the caller has `-WhatIf` active; that registration does not restore resources or write files.

## Dependencies and effects

Reads the resource lock; verifies bytes before reuse; delegates selected package preparation to the workspace's `scripts/Restore-CoreResources.ps1`, falling back to the restore script beside this library when a staged workspace carries none; optionally loads the pinned assembly. `-WhatIf` returns Planned without restoring. `-Confirm` controls preparation. Loaded assembly identity is checked by hash. Progress distinguishes extraction into a fresh checkout from replacement of a resource with a mismatched checksum.

## Critical review and verdict

Source: [Resources.psm1:17](../../../scripts/lib/Resources.psm1#L17). A mismatching assembly already loaded into the process requires restart. Native source-built resources require an explicit build; product import does not call this helper.

Verdict: suitable within the documented boundary; qualification evidence belongs in the companion test reports.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reports whether a managed type name is already resolvable in the current process.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/Resources.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
