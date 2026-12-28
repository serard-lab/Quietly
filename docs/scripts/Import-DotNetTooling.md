# Import-DotNetTooling.ps1

<!-- script-source:begin -->
Source file: [`Import-DotNetTooling.ps1`](../../scripts/Import-DotNetTooling.ps1)
<!-- script-source:end -->

## Purpose

Perform the initial copy of the shared .NET tooling into this repository's entry-point,
library and documentation layout. The source tests are not imported: the Pester tests
under `test/scripts` cover these libraries.

## Usage and parameters

```powershell
./scripts/Import-DotNetTooling.ps1 -SourceWorkspace C:/code/FrenchExDev/FrenchExDev_i2 -WhatIf
```

SourceWorkspace explicitly selects the source workspace. DestinationRoot defaults to
this Quietly checkout. The fixed inventory contains seven authored source/guide files.

## Dependencies and effects

Uses PowerShell/.NET file APIs only. All source files are validated first. Approval
creates missing parent directories and copies UTF-8/LF text. Only the entry points are adapted:
their module imports move to `lib/`. Libraries and guides are copied unchanged.
Existing destination files are always preserved, including repository-specific integration.

## Findings

- scripts/Import-DotNetTooling.ps1:40 guards every initial copy.
- This is an initial importer, not an update synchronizer: maintained copies are never
  overwritten. CI process/environment integration and mirrored critical reviews are maintained here.
- `test/scripts/integration/entrypoints/Import-DotNetTooling.Tests.ps1` exercises preview, inventory
  placement, entry-point adaptation and existing-file preservation on a synthetic source tree; no external
  monorepo is needed to run it.

## Verdict

Suitable for reproducible initial copying. Review and validate integrations before adopting
an imported version; importing alone does not qualify its behavior.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

## Line endings

Fixed finding: line endings were normalized by replacing CRLF only, so a lone CR survived in LF-only output. They now go through [`ConvertTo-QuietLfText`](lib/TextLines.md) from [TextLines](lib/TextLines.md), the repository's shared line-ending rule, which also converts a lone CR and keeps every other character.

<!-- script-contract:begin -->
## Execution contract

Purpose: Copies the shared .NET tooling into the repository's script/library/test layout.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/Import-DotNetTooling.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
