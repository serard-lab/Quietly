# Compare-EngineMutationRuns.ps1

<!-- script-source:begin -->
Source file: [`Compare-EngineMutationRuns.ps1`](../../scripts/Compare-EngineMutationRuns.ps1)
<!-- script-source:end -->

## Purpose and usage

Compares the times of the engine mutation batches of finished CI runs, for example before and after a change of the split.

```powershell
pwsh -NoProfile -File scripts/Compare-EngineMutationRuns.ps1 -RunId 51885820149,51975536358
```

| Options | Behavior |
| --- | --- |
| `RunId` | Finished runs of `companions-ci.yml`, separated by commas, in the order to show them. |
| `Repository` | GitHub `owner/repository`. Defaults to `serard-lab/Quietly`. |

It returns one object per run. Minutes are those of the whole job of each batch, setup included.

| Property | Meaning |
| --- | --- |
| `Batches`, `Failed` | batch jobs of the run, and those that did not succeed |
| `Longest`, `LongestBatch`, `Shortest`, `Average`, `Deviation` | how even the batches are |
| `Total` | runner time of all batches |
| `LastStart` | from the first batch start to the last one: the wait for free runners |
| `Elapsed` | from the first batch start to the end of the last batch |

Errors: `EngineMutationRunWithoutBatches` (the run planned no mutation), `EngineMutationRunUnfinished`, `EngineMutationRunInvalid` (an answer that is no job listing), `EngineMutationRunTooLong` (more than 2,000 jobs) and `PullRequestMetadataUnavailable` (the GitHub CLI failed).

## Dependencies and side effects

Imports [EngineMutationRuns.psm1](lib/EngineMutationRuns.md). Runs `gh api` (read-only) with its own login. Writes nothing, locally or on GitHub. `-WhatIf` returns before any request.

## Critical review and verdict

- **Compare like with like.** A run whose batches reused their reports takes minutes. Compare runs that mutated every batch.
- **Batch numbers.** A batch of the same number holds other sources once the split changes: compare the spread, not one number.
- **Reruns.** GitHub lists the latest attempt of each job, so a rerun of failed jobs stretches `LastStart` and `Elapsed`.

Tests:

- `test/scripts/unit/lib/EngineMutationRuns.Tests.ps1`: every figure, the ignored jobs, the pages, and every refusal.
- `test/scripts/integration/entrypoints/Compare-EngineMutationRuns.Tests.ps1`, with a double of the GitHub CLI: two runs, a run without a batch, and a `-WhatIf` that sends nothing.

<!-- script-contract:begin -->
## Execution contract

Purpose: Compares the times of the engine mutation batches of finished CI runs, one line of figures per run.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
