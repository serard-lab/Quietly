# EngineMutationRuns.psm1

<!-- script-source:begin -->
Source file: [`lib/EngineMutationRuns.psm1`](../../../scripts/lib/EngineMutationRuns.psm1)
<!-- script-source:end -->

## Purpose

The times of the engine mutation batches of finished CI runs, summarized to compare one run with another.

## Usage

```powershell
Import-Module ./scripts/lib/EngineMutationRuns.psm1 -DisableNameChecking
Compare-QuietEngineMutationRuns -RunId 51885820149,51975536358 -Repository serard-lab/Quietly
```

| Function | Role |
| --- | --- |
| `Compare-QuietEngineMutationRuns` | one object of figures per run, in the order given ([Compare-EngineMutationRuns.ps1](../Compare-EngineMutationRuns.md)) |

A batch is a job named `Engine mutation (batch N of M)`, the name that `companions-ci.yml` gives it. `-GitHubCommand` replaces the GitHub CLI in tests.

## Dependencies

`PullRequestUpdates.psm1` (`Invoke-QuietPullRequestTool`), which runs `gh` with a bounded time and output.

## Side effects

None: it reads the job listing of each run.

## Findings

- DESIGN: the job name is the only link with the workflow. A renamed job gives `EngineMutationRunWithoutBatches`, not wrong figures.

## Verdict

Small and read-only, with its figures and refusals tested by code. Ready for use.

<!-- script-contract:begin -->
## Execution contract

Purpose: Lists the engine mutation batch jobs of one hosted run: the number, conclusion, start and end of each.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
