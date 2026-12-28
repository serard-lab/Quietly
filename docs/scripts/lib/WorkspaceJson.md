# WorkspaceJson.psm1

<!-- script-source:begin -->
Source file: [`lib/WorkspaceJson.psm1`](../../../scripts/lib/WorkspaceJson.psm1)
<!-- script-source:end -->

## Purpose and usage

Exports `Write-WorkspaceJson -Path <file> -Value <metadata>` to publish UTF-8 JSON with LF
line endings through a same-directory temporary file and an atomic replacement. Creates
missing parent directories and removes its owned temporary file on failure.

## Dependencies and effects

Uses PowerShell JSON conversion and System.IO only. Import with `-DisableNameChecking
-ErrorAction Stop`; import defines the function without writing files or initializing a product.
Common re-exports this command; SourceIdentity imports it directly to write build manifests.
This shared dependency avoids a Common/SourceIdentity import cycle.

The function writes only when explicitly invoked. It is an internal writer used by guarded
operations and progress reporters, and delegates preview policy to those callers. It performs
no native execution, network access or automatic business-output capture. Its JSON depth is 32.

## Validation and limits

[`unit/lib/WorkspaceJson.Tests.ps1`](../../../test/scripts/unit/lib/WorkspaceJson.Tests.ps1) checks
missing parents, BOM-free UTF-8 with LF, relative paths, the 32 levels kept below the root object and the type name written past them, single-move
replacement, temporary-file cleanup on failure, and the bounded retry while the
destination is held. The move and the wait are the private `Move-QuietWorkspaceJsonTemporary` and `Wait-QuietWorkspaceJsonRetry -Milliseconds`, so the tests replace both with doubles and judge the whole retry policy on every host: on Windows only, an access refusal (5), a sharing violation (32) or a lock violation (33) on an existing destination is retried seven times, after waits of 20, 40, 80, 160, 320, 640 and 740 ms, two seconds in all, so that a machine busy with several test runs does not end one of them; the eighth failure, any other error code, an absent destination and any failure on another platform are raised at once. Windows tests also hold a real file.
Atomic replacement does not promise durable storage after a machine crash.

## Line endings

Its JSON output is normalized to LF through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, instead of a local `Replace` chain. `ConvertTo-Json` escapes CR inside strings, so the written bytes are unchanged.

<!-- script-contract:begin -->
## Execution contract

Purpose: Waits before the next attempt to replace a locked destination.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
