# DotNetLocks.psm1

<!-- script-source:begin -->
Source file: [`lib/DotNetLocks.psm1`](../../../scripts/lib/DotNetLocks.psm1)
<!-- script-source:end -->

## Purpose

Maintain external SDK/CI dependency locks and runtime project pins through explicit metadata and file
policies. Exports Resolve-DotNetBaseImage, Get-DotNetBaseImageTags, Update-DotNetCiLock,
Get-DotNetRuntimeFrameworkPlan and Update-DotNetRuntimeFrameworkVersion.

## Usage and parameters

```powershell
Import-Module ./scripts/lib/DotNetLocks.psm1
$base = Resolve-DotNetBaseImage -Image debian -Tag bookworm-slim
$plans = Update-DotNetCiLock -IncludeDevelopmentLock -RefreshBaseImages -PlanOnly
$runtime = Get-DotNetRuntimeFrameworkPlan -Version 11.0.0
```

See the [user guide](../../README-dotnet-and-global-dot-json.md) and mirrored entry
points for SDK/global.json, runtime/framework/path and optional image-tag parameters.
The planner is read-only; public network/write operations support WhatIf/Confirm.

## Dependencies and effects

The module imports DotNetReadiness and TextLines. The private `New-DotNetRegistryClient`
sets a 20-second timeout and an 8 MiB response limit for each request. Registry requests
use HTTPS on fixed official hosts. Anonymous bearer tokens stay in memory and are never
returned. SDK/runtime hashes come from the
existing official metadata reader. No SDK archives or container layers are downloaded.
Approved writes use original-byte backups, observed-source hash checks and atomic
per-file replacement. Import itself performs no business I/O.

## Findings

- `scripts/lib/DotNetLocks.psm1:29` checks the host. The request at line 42 reads the first
  digest header and hashes the received bytes. The resolver at line 65 checks the exact
  lowercase digest and required platforms before returning a reference.
- Line 119 rejects duplicate JSON properties, including objects inside arrays. Lock files
  and registry indexes accept up to 64 nested JSON containers. Line 140 requires a unique
  canonical archive record for each RID and format.
- Line 152 checks the original hash before backup and again before replacement. Unchanged
  files get no backup. There is no cross-file
  transaction or guarantee against every concurrent filesystem race.
- Line 170 preserves unrelated tool/version fields while aligning the exact global.json SDK
  across four Linux and optionally two Windows archives. OS tag changes are opt-in and
  remain unqualified until package compatibility and real image execution are tested.
- Line 246 (`Get-DotNetRuntimeFrameworkPlan`) edits only validated runtime property spans. DTDs, links, out-of-root files,
  unresolved/ambiguous framework conditions and implicit downgrades are rejected.
- Lines 274-281 discover `.csproj`/`.props` files through a recursive `DirectoryInfo` enumeration.
  hidden entries are included, generated/tool directories are pruned, and any reparse point
  (junction or symbolic link) fails the plan instead of being followed. Recursion depth is
  bounded by the source tree depth.
- Offline fixtures exercise loopback HTTP, malformed input, byte hashes, backup names,
  concurrent change detection and both path comparison policies. A single unconditional
  framework differing only in case is reported as ambiguous. Review that pin manually.

## Verdict

A cohesive reviewed library under scripts/lib, with explicit exports and no import-time
network/business effects. Native image builds, product binaries and the hosted release
matrix require their own evidence after pin changes.

## Line endings

Fixed finding: line endings were normalized by replacing CRLF only, so a lone CR survived in LF-only output. They now go through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, which also converts a lone CR and keeps every other character.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the nesting limit shared by lock files and registry indexes.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 4.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
