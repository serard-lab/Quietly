# PullRequestCaches.psm1

<!-- script-source:begin -->
Source file: [`lib/PullRequestCaches.psm1`](../../../scripts/lib/PullRequestCaches.psm1)
<!-- script-source:end -->

## Purpose and usage

Lists and deletes the GitHub Actions caches saved in the scope of one pull request (`refs/pull/<number>/merge`). [Remove-PullRequestCaches.ps1](../Remove-PullRequestCaches.md) is its entry point. Import is inert.

| Export | Contract |
| --- | --- |
| `Get-QuietPullRequestCaches -Repository -Number [-GitHubCommand]` | `{Id, Key, Bytes}` of each cache of the pull request, in listing order, each id once. |
| `Remove-QuietPullRequestCaches -Repository -Number [-Apply] [-GitHubCommand]` | The report `{Repository, Ref, Found, Bytes, Deleted, Failed}`. Deletes only with `-Apply`, behind `ShouldProcess` with a high confirm impact. |

The listing asks GitHub for pages of 100 caches filtered by ref, one bounded request per page, and stops at the first page with fewer than 100. The whole list is read before the first deletion, so pages never shift under the reader. Each cache is then deleted by id.

| Error | Cause |
| --- | --- |
| `PullRequestCacheListingInvalid` | A page is not a JSON object with an `actions_caches` array, or a cache has no integer `id` of at least 1, no integer `size_in_bytes` of at least 0, or no text `key`. |
| `PullRequestCacheListingUnfiltered` | A listed cache has a `ref` other than the scope of the pull request, compared with exact case. Nothing is deleted. |
| `PullRequestCacheListingTooLong` | One hundred full pages were read (10000 caches). Nothing is deleted. |
| `PullRequestCacheDeleteFailed: <failed> of <found>` | At least one deletion failed. Every other cache was still tried. |
| `PullRequestMetadataUnavailable: gh` | The GitHub CLI failed, timed out after 60 s or wrote more than 262144 characters ([PullRequestUpdates.psm1](PullRequestUpdates.md)). |

`Repository` must match `owner/name` with letters, digits, `_`, `.` and `-` only, so it cannot carry a query or another path segment into the request.

## Dependencies and side effects

Imports `PullRequestUpdates.psm1` for `Invoke-QuietPullRequestTool`, the bounded `gh` runner. `-GitHubCommand` replaces it with a script block that receives the argument vector; the tests use it. The only effect is the deletion of remote caches, with `-Apply`. Nothing is written locally and no token is read here.

## Critical review and verdict

- `scripts/lib/PullRequestCaches.psm1:37` fails closed on a cache of another ref. The ref filter is applied by GitHub; if it were ignored, an unchecked loop would delete every cache of the repository.
- `scripts/lib/PullRequestCaches.psm1:72` counts a failed deletion and continues. A cache evicted between the listing and its deletion fails this way, so the run reports a failure that needs no action; a second run confirms it.
- The page size and the page limit are literals. A pull request with more than 10000 caches needs several runs.

Tests: `test/scripts/unit/lib/PullRequestCaches.Tests.ps1`, with a GitHub CLI double.
- Listing: exact request arguments, the 99, 100 and 203 cache boundaries, a repeated cache, the hundred-page limit, five foreign refs, ten malformed pages and eleven malformed caches.
- Arguments: seven rejected repositories and two rejected numbers, before any request.
- Deletion: report only, deletion in listing order, `-WhatIf`, an empty pull request, failures that do not stop the loop, and no deletion after a refused listing.
- A 40-case property: the deletions are exactly the listed caches, whatever the page count and the failing ids.

Verdict: a small, fail-closed deletion, covered by its mutation target.

<!-- script-contract:begin -->
## Execution contract

Purpose: Lists the GitHub Actions caches saved in the scope of one pull request.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
