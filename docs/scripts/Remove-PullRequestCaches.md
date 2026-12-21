# Remove-PullRequestCaches.ps1

<!-- script-source:begin -->
Source file: [`Remove-PullRequestCaches.ps1`](../../scripts/Remove-PullRequestCaches.ps1)
<!-- script-source:end -->

## Purpose and usage

Reports the GitHub Actions caches saved in the scope of one pull request and, with `-Apply`, deletes them. A pull request saves its caches under `refs/pull/<number>/merge`. Once it is closed nothing reads that scope again, but its caches still count against the 10 GiB of the repository and can push out the caches of `develop`. The [pr-cache-cleanup.yml](../ci/github/script-pr-cache-cleanup.md) workflow runs this script when a pull request closes, with `-HeadBranch` so the script mutation seeds of its runs go too.

While the pull request is open, the `image-caches` job of [companions-ci.yml](../ci/github/script-companions-ci.md) runs it with `-SupersededFamily`: each new image of a target saves a BuildKit cache and an image archive under a new content key, and the older ones would fill the 10 GiB until GitHub evicts the caches other runs still need.

```powershell
pwsh -NoProfile -File scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7                          # report only
pwsh -NoProfile -File scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -Apply -WhatIf           # preview the deletion
pwsh -NoProfile -File scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -Apply -Confirm:$false   # delete
pwsh -NoProfile -File scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -SupersededFamily serard-lab-quietcli-buildkit-v2,serard-lab-quietcli-ci-archive-v1   # superseded image caches only
pwsh -NoProfile -File scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -HeadBranch fix/x -RepositoryId 1   # caches and mutation seeds
```

| Options | Behavior |
| --- | --- |
| `Repository` | GitHub `owner/repository`. |
| `Number` | Pull request number, at least 1. |
| `SupersededFamily` | Cache key families. Only the caches of those families that a newer cache of the same family and scope replaces are selected; every other cache stays. |
| `HeadBranch` | Head branch of the pull request. The script mutation seed artifacts of its pull request runs are selected too, behind their own `ShouldProcess`. |
| `RepositoryId` | Id of the repository, required with `HeadBranch`: the runs of a fork's branch of the same name are left out. |
| `Apply` | Deletes the selected caches and seeds. Without it nothing is deleted. The deletion asks for confirmation: pass `-Confirm:$false` where nobody can answer. |

The cache report is `{Repository, Ref, Found, Bytes, Kept, Deleted, Failed}`; `Kept` counts the newest cache of each superseded group. With `-HeadBranch` the seed report `{Repository, Branch, Runs, Found, Bytes, Deleted, Failed}` follows. Errors are those of [PullRequestCaches.psm1](lib/PullRequestCaches.md) and [MutationSeeds.psm1](lib/MutationSeeds.md).

## Dependencies and side effects

Imports `lib/PullRequestCaches.psm1` and `lib/MutationSeeds.psm1`, which run the GitHub CLI through the bounded process helper. `gh` reads its token from `GH_TOKEN` or from its own login; the script never reads, prints or passes a token. Deleting caches and artifacts needs the `actions: write` permission. Nothing is written locally.

## Critical review and verdict

- A deleted cache or seed cannot be restored. The only loss is time: the next run that wanted it saves a new one.
- A superseded cache is chosen by its creation date. Two runs that save the same group out of order leave the newer cache, which may not be the image the head now uses; the next run saves its own again.
- The script deletes only caches whose `ref` is exactly the scope of the pull request. A listing that holds any other ref stops the run before the first deletion.
- A run that is still saving caches or seeds when the pull request closes can add them after the cleanup. Caches stay until GitHub evicts them, seeds until their 30 days of retention end.

Tests: `test/scripts/integration/entrypoints/Remove-PullRequestCaches.Tests.ps1` runs the entry point in a child process with a GitHub CLI double first on `PATH`. It checks the report-only run, the deletion, the `-WhatIf` preview, a failed deletion, a listing of another ref, the superseded families, the seed report and deletion and their previews, `-HeadBranch` without `-RepositoryId` and rejected arguments, each with the exact commands the double received.

Verdict: an explicit, previewable deletion bounded to one pull request scope and the runs of its branch.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reports the GitHub Actions caches saved in the scope of one pull request and, with Apply, deletes them.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
