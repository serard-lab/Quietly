# Watch-Tests.ps1

<!-- script-source:begin -->
Source file: [`Watch-Tests.ps1`](../../scripts/Watch-Tests.ps1)
<!-- script-source:end -->

## Purpose and usage

This entry point preserves its parameters and defaults and forwards explicitly bound parameters, including standard preview options, to [Watch-Tests.psm1](lib/Watch-Tests.md). See that library for the full operation, dependencies, examples, effects and validation limits.

## Dependencies and effects

Imports its local library using `-DisableNameChecking -ErrorAction Stop` and invokes `Invoke-QuietScriptWatchTests`. Before that, a session without a profile switches its console to UTF-8 ([`Initialize-CiConsoleEncoding`](lib/Ci.Process.md)): the monitor opens a new console window on the OEM code page, which would print the live marks `✓`, `✗` and `∞` as look-alike letters. The library retains the original operation guards and output contract. Import alone does not run the operation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Read-only resizing monitor; closes automatically after a saved terminal result.

Boundary: **ReadOnly**. Preview API: **Unclassified**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
