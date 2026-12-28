# Invoke-ContainerRuntimeDiagnosis.ps1

<!-- script-source:begin -->
Source file: [`Invoke-ContainerRuntimeDiagnosis.ps1`](../../scripts/Invoke-ContainerRuntimeDiagnosis.ps1)
<!-- script-source:end -->

## Purpose and usage

This entry point preserves its parameters and defaults and forwards explicitly bound parameters, including standard preview options, to [Invoke-ContainerRuntimeDiagnosis.psm1](lib/Invoke-ContainerRuntimeDiagnosis.md). See that library for the full operation, dependencies, examples, effects and validation limits.

## Dependencies and effects

Imports its local library using `-DisableNameChecking -ErrorAction Stop` and invokes `Invoke-QuietScriptInvokeContainerRuntimeDiagnosis`. The library retains the original operation guards and output contract. Import alone does not run the operation.

## Critical review and verdict

Fixed defect: `-ExpectedRuntimeIdentifier` was validated with `^linux-(musl-)?(x64|arm64)$`, whose `$` also accepts a trailing line break, so `"linux-x64`n"` reached the library. The pattern is now anchored with `\A` and `\z`, like the library's own parameter. Verdict: a thin, correct forwarding entry point.

<!-- script-contract:begin -->
## Execution contract

Purpose: Diagnoses a prepared Linux image without pulling, rebuilding, installing or changing RID guards.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
