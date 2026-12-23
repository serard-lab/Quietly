# Show-ColdStartMatrixReport.ps1

<!-- script-source:begin -->
Source file: [`Show-ColdStartMatrixReport.ps1`](../../scripts/Show-ColdStartMatrixReport.ps1)
<!-- script-source:end -->

## Purpose and usage

This entry point preserves its parameters and defaults and forwards explicitly bound parameters, including standard preview options, to [Show-ColdStartMatrixReport.psm1](lib/Show-ColdStartMatrixReport.md). See that library for the full operation, dependencies, examples, effects and validation limits.

## Dependencies and effects

Imports its local library using `-DisableNameChecking -ErrorAction Stop` and invokes `Invoke-QuietScriptShowColdStartMatrixReport`. The library retains the original operation guards and output contract. Import alone does not run the operation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Renders every cold-start A/B report found on disk (Windows and every Linux container run) as one table, without rerunning any measurement. Repeatable: re-run any time after Invoke-ColdStartMatrix.ps1 (or any individua...

Boundary: **ReadOnly**. Preview API: **Unclassified**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
