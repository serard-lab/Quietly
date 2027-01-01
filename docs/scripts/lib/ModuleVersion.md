# ModuleVersion.psm1

<!-- script-source:begin -->
Source file: [`lib/ModuleVersion.psm1`](../../../scripts/lib/ModuleVersion.psm1)
<!-- script-source:end -->

## Purpose and usage

`Invoke-QuietScriptNewVersion` implements [New-Version.ps1](../New-Version.md).
It accepts an exact version or a per-module bump, a business module selection and a
workspace root. It returns a summary row per module for both applied and previewed edits.

`Get-QuietCoreDependencyPlan` and `Update-QuietCoreDependency` implement
[Set-QuietCoreDependency.ps1](../Set-QuietCoreDependency.md). The first plans the edit of one manifest and writes
nothing. The second writes an approved plan through the same staged file replacement.

## Dependencies and effects

[WorkspaceProjects](WorkspaceProjects.md) discovers manifest paths and module aliases.
[ReleaseTags](ReleaseTags.md) supplies the literal editors of a version and of a declared minimum. The library import
only declares functions and loads its dependencies. The exported command plans the
whole batch before requesting approval for writes. Unchanged manifests are skipped.

`New-QuietModuleVersionStage` assigns matching `.tmp` and `.bak` paths with a unique suffix beside each manifest. On Unix the replacement inherits the original file mode. All temporary files are removed in the cleanup block. Backup cleanup follows only after all replacements have succeeded. A rollback checks the exact updated text before restoring each original and lists the backup paths that still need recovery.

## Findings

- The [bump calculation](../../../scripts/lib/ModuleVersion.psm1#L16) requires a
  three-part numeric version and checks overflow for the component or preview counter.
- The [replacement routine](../../../scripts/lib/ModuleVersion.psm1) stages UTF-8
  files beside their manifests and checks that the original text still matches before
  each replacement. These checks do not lock out concurrent external writers.
- The [rollback routine](../../../scripts/lib/ModuleVersion.psm1) preserves original
  backups if a file cannot be restored. A failed restoration reports their paths.
- The [retry helper](../../../scripts/lib/ModuleVersion.psm1#L40) restores each manifest
  up to five times, 100 ms more apart each time, while another process holds it. A
  scanner or an indexer on Windows can hold a file replaced a moment earlier. Any other
  error stops the restoration at once.

## Verdict

Use through the script entry point for local manifest edits. The focused tests cover
version arithmetic, malformed versions, scope, dry runs and the full child-process
sequence from setting a preview to bumping its counter and patch.

<!-- script-contract:begin -->
## Execution contract

Purpose: Increments a three-part module version or its numeric preview counter.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
