# MutationSeeds.psm1

<!-- script-source:begin -->
Source file: [`lib/MutationSeeds.psm1`](../../../scripts/lib/MutationSeeds.psm1)
<!-- script-source:end -->

## Purpose and usage

Finds and deletes the script mutation seeds: the artifacts `serard-lab-quietly-script-mutation-seed-<os>-<batch>` that each batch of [tooling-ci.yml](../../ci/github/script-tooling-ci.md) uploads with its PSMutant report, for the next run to restore. [Select-MutationSeed.ps1](../Select-MutationSeed.md) and [Remove-PullRequestCaches.ps1](../Remove-PullRequestCaches.md) are its entry points. The engine mutation batches of [companions-ci.yml](../../ci/github/script-companions-ci.md) find their previous report with the same function; those artifacts are not seeds by name, so `Remove-QuietMutationSeeds` leaves them to their 14-day retention. Import is inert.

| Export | Contract |
| --- | --- |
| `Find-QuietMutationSeed -Repository -Name -RepositoryId -HeadRepositoryId -Branch [-TrustedBranch] [-GitHubCommand]` | `{Id, RunId, Branch, Created, Own}` of the seed the run may restore, or nothing. |
| `Remove-QuietMutationSeeds -Repository -Branch -RepositoryId [-Apply] [-GitHubCommand]` | The report `{Repository, Branch, Runs, Found, Bytes, Deleted, Failed}`. Deletes only with `-Apply`, behind `ShouldProcess` with a high confirm impact. |

`Find-QuietMutationSeed` lists the artifacts of that exact name, 100 per page, and accepts an unexpired one when its run is of the same branch and head repository (`Own`), or of a trusted branch whose head repository is this one. A seed of its own branch comes first, then the newest, then the higher id. These are the scopes in which the run could restore a GitHub Actions cache, so an artifact brings no input a cache could not.

`Remove-QuietMutationSeeds` lists the `pull_request` runs of the branch whose head repository is this one, then the artifacts of each run, and selects the unexpired ones whose name starts with the seed prefix, compared ordinally. Everything is read before the first deletion.

| Error | Cause |
| --- | --- |
| `MutationSeedListingInvalid` | A page is not a JSON object with the expected array, or an artifact or a run lacks a typed field: an integer `id` of at least 1, a text `name`, an integer `size_in_bytes` of at least 0, a boolean `expired`, a UTC `created_at`. |
| `MutationSeedListingUnfiltered` | A listed artifact has another name, or a listed run another branch or event, compared with exact case. Nothing is selected or deleted. |
| `MutationSeedListingTooLong` | Twenty full pages of artifacts or runs, or ten full pages of one run's artifacts, were read. Nothing is deleted. |
| `MutationSeedDeleteFailed: <failed> of <found>` | At least one deletion failed. Every other seed was still tried. |
| `PullRequestMetadataUnavailable: gh` | The GitHub CLI failed, timed out after 60 s or wrote more than 262144 characters ([PullRequestUpdates.psm1](PullRequestUpdates.md)). |

## Dependencies and side effects

Imports `PullRequestUpdates.psm1` for `Invoke-QuietPullRequestTool`, the bounded `gh` runner. `-GitHubCommand` replaces it with a script block that receives the argument vector; the tests use it. The only effect is the deletion of remote artifacts, with `-Apply`. Nothing is written locally and no token is read here.

## Critical review and verdict

- `scripts/lib/MutationSeeds.psm1:103` trusts another branch only when its run came from this repository: a fork can name a branch `develop`, and its seed would otherwise reach every pull request based on `develop`.
- `scripts/lib/MutationSeeds.psm1:128` keeps four fields of each run with a `jq` projection: a full page of runs exceeds the bounded output of the runner. The spaces in the expression make every caller quote it, so the Windows shim of `gh` never reads its `|` as a pipe.
- `scripts/lib/MutationSeeds.psm1:192` counts a failed deletion and continues. A seed that expired between the listing and its deletion fails this way; a second run confirms it.
- The seed prefix is a literal shared with the workflow; `ToolingCi.Tests.ps1` checks that both agree.

Tests: `test/scripts/unit/lib/MutationSeeds.Tests.ps1`, with a GitHub CLI double that answers by endpoint.
- Find: own branch, trusted fallback, a fork's branch named like a trusted one, a fork's own pull request, exact case, ranking ties, instants, expired and runless artifacts, empty trusted names, page boundaries and the twenty-page limit, refused names, pages and artifacts, rejected arguments.
- Remove: report only, deletion in listing order, `-WhatIf`, runs of another repository, repeated runs, the page limits of runs and artifacts, the prefix with exact case, failures that do not stop the loop, refused listings before any deletion, rejected arguments.
- Two properties: the selected seed is the one a reference ranking picks, and the deletions are exactly the unexpired seeds of this repository's runs, whatever the failures.

Verdict: a fail-closed selection and deletion with the trust of the cache scopes, covered by its mutation target.

<!-- script-contract:begin -->
## Execution contract

Purpose: Parses one page of a GitHub listing and returns its array of entries.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
