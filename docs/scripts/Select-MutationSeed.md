# Select-MutationSeed.ps1

<!-- script-source:begin -->
Source file: [`Select-MutationSeed.ps1`](../../scripts/Select-MutationSeed.ps1)
<!-- script-source:end -->

## Purpose and usage

Selects the script mutation seed that a batch of [tooling-ci.yml](../ci/github/script-tooling-ci.md) restores before its campaign. A seed is the PSMutant report directory, `.cache/script-mutation`, that an earlier run of the same batch uploaded as the artifact `serard-lab-quietly-script-mutation-seed-<os>-<batch>`. With it PSMutant reuses the verdicts of the mutants whose code and tests did not change. The batches used to keep that report in a GitHub Actions cache, but image caches fill the 10 GiB of the repository and GitHub evicted it before the next run.

Each engine mutation batch of [companions-ci.yml](../ci/github/script-companions-ci.md) uses the same selection to find its previous report, the artifact `serard-lab-quietly-engine-mutation-<os>-batch<n>`. [Measure-EngineQualification.ps1](Measure-EngineQualification.md) then decides whether that report still stands.

```powershell
pwsh -NoProfile -File scripts/Select-MutationSeed.ps1 -Repository owner/repository -Name serard-lab-quietly-script-mutation-seed-Linux-batch-01 -RepositoryId 1 -HeadRepositoryId 1 -Branch fix/x -TrustedBranch develop
```

| Options | Behavior |
| --- | --- |
| `Repository` | GitHub `owner/repository` that runs the workflow. |
| `Name` | Exact artifact name of the batch's seed, or of its engine mutation report. |
| `RepositoryId` | Id of that repository. |
| `HeadRepositoryId` | Id of the repository the code of the run comes from: the head of a pull request, else the repository itself. |
| `Branch` | Branch of the run: the head branch of a pull request, else the branch the run is for. |
| `TrustedBranch` | Branches of the repository whose seeds the run may also restore: the base branch and the default branch. Empty names are ignored, so an empty `github.base_ref` needs no special case. |
| `OutputPath` | GitHub output file. With it the script appends `artifact-id` and `run-id` when it found a seed, behind `ShouldProcess`. |

The script prints `Mutation seed: none for <name>` or `Mutation seed: artifact <id> of run <id>, branch <branch>, saved <ISO 8601 date>`. The trust rules and errors are those of [MutationSeeds.psm1](lib/MutationSeeds.md).

## Dependencies and side effects

Imports `lib/MutationSeeds.psm1`, which runs the GitHub CLI through the bounded process helper. `gh` reads its token from `GH_TOKEN` or from its own login; the script never reads, prints or passes a token. Listing artifacts needs the `actions: read` permission. The only local effect is the append to `OutputPath`.

## Critical review and verdict

- The workflow step and its download run with `continue-on-error`: a seed only saves time, so a failed lookup runs the campaign without one: a script batch then prints `cache=empty`, an engine batch runs its mutants.
- A seed is trusted exactly where a GitHub Actions cache would be: the run's own branch and head repository, or a base or default branch of this repository. A fork's branch named like a trusted branch is refused.
- A seed of the base branch exists only once a run of that branch saved one; until then a new pull request starts empty.

Tests: `test/scripts/integration/entrypoints/Select-MutationSeed.Tests.ps1` runs the entry point in a child process with a GitHub CLI double first on `PATH`. It checks the outputs written, the fallback to a trusted branch, no seed, the print-only run, the `-WhatIf` preview, a refused listing and rejected arguments.

Verdict: a read-only selection whose only write is the output file, previewable and fail-soft in the workflow.

<!-- script-contract:begin -->
## Execution contract

Purpose: Selects the newest mutation seed artifact a batch may restore and writes its run to the GitHub outputs.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
