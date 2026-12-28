# Get-EngineMutationDrift.ps1

<!-- script-source:begin -->
Source file: [`Get-EngineMutationDrift.ps1`](../../scripts/Get-EngineMutationDrift.ps1)
<!-- script-source:end -->

## Purpose and usage

Compares the time that `build/engine-mutation-times.json` predicts for each engine mutation batch with the time its mutants took. It tells whether the table needs a refresh with [Update-EngineMutationTimes.ps1](Update-EngineMutationTimes.md).

```powershell
gh run download <run-id> -R <owner>/<repository> -p '*engine-mutation-Windows-batch*' -D ./.claude_tmp/engine-mutation
./scripts/Get-EngineMutationDrift.ps1 -ReportRoot ./.claude_tmp/engine-mutation | Sort-Object Ratio -Descending | Format-Table
```

| Options | Behavior |
| --- | --- |
| `ReportRoot` | Downloaded batch artifacts, or report files. Every `engine-qualification.json` below a directory is read. |
| `WorkspaceRoot` | Checkout that holds the table and every source the reports name. Defaults to the parent of `scripts/`. |

It returns one `{Batch, PredictedSeconds, MeasuredSeconds, Ratio, Files}` object per measured batch. A ratio above 1 is a batch that took longer than predicted. Skipped batches and errors are those of [Update-EngineMutationTimes.ps1](Update-EngineMutationTimes.md).

## Dependencies and side effects

Imports `lib/EngineQualification.psm1` (the engine sources) and [EngineMutationTimes.psm1](lib/EngineMutationTimes.md). Runs `git` (read-only) to list the sources. Writes nothing and uses no network. `-WhatIf` returns before any import or read.

## Critical review and verdict

- **The table of the checkout.** The prediction comes from the current table, not from the one the run used. Read the drift before the refresh: right after it, the ratios of the same run are 1 by construction.
- **No threshold.** The script reports; whether a refresh is worth a campaign that mutates the moved sources again is a decision.

Tests:

- `test/scripts/unit/lib/EngineMutationTimes.Tests.ps1`: the figures, a source without an entry, a skipped batch and an unchanged table.
- `test/scripts/integration/entrypoints/Get-EngineMutationDrift.Tests.ps1`: a child process that writes nothing, its `-WhatIf` and a malformed report.

<!-- script-contract:begin -->
## Execution contract

Purpose: Compares the time that build/engine-mutation-times.json predicts for each engine mutation batch with the time it took.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
