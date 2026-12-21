# PullRequestCaches.psm1

<!-- script-source:begin -->
Source file: [`lib/PullRequestCaches.psm1`](../../../scripts/lib/PullRequestCaches.psm1)
<!-- script-source:end -->

## Purpose and usage

Lists and deletes the GitHub Actions caches saved in the scope of one pull request (`refs/pull/<number>/merge`). [Remove-PullRequestCaches.ps1](../Remove-PullRequestCaches.md) is its entry point. Import is inert.

| Export | Contract |
| --- | --- |
| `Get-QuietPullRequestCaches -Repository -Number [-GitHubCommand]` | `{Id, Key, Bytes, Created}` of each cache of the pull request, in listing order, each id once. |
| `Remove-QuietPullRequestCaches -Repository -Number [-SupersededFamily] [-Apply] [-GitHubCommand]` | The report `{Repository, Ref, Found, Bytes, Kept, Deleted, Failed}`. Deletes only with `-Apply`, behind `ShouldProcess` with a high confirm impact. |

The listing asks GitHub for pages of 100 caches filtered by ref, one bounded request per page, and stops at the first page with fewer than 100. The whole list is read before the first deletion, so pages never shift under the reader. Each cache is then deleted by id.

With `-SupersededFamily` only superseded caches are selected. A key `<family>-<scope>-<64 lowercase hex>[-<suffix>]` belongs to the group of the text before its hash, such as `serard-lab-quietcli-buildkit-v2-linux-x64`; the `-renew-<run>-<attempt>` suffix of a renewed cache stays in the same group. Each group keeps its newest cache by creation instant, then by id, counted in `Kept`; the others are selected. A key of another shape, such as a hash in capitals, stays. A family is text, never a pattern: it must start and end with a letter or digit and hold only letters, digits, `.`, `_` and `-`.

| Error | Cause |
| --- | --- |
| `PullRequestCacheListingInvalid` | A page is not a JSON object with an `actions_caches` array, or a cache has no integer `id` of at least 1, no integer `size_in_bytes` of at least 0, no text `key`, or no UTC `created_at` such as `2026-12-20T10:00:00Z`. |
| `PullRequestCacheListingUnfiltered` | A listed cache has a `ref` other than the scope of the pull request, compared with exact case. Nothing is deleted. |
| `PullRequestCacheListingTooLong` | One hundred full pages were read (10000 caches). Nothing is deleted. |
| `PullRequestCacheDeleteFailed: <failed> of <found>` | At least one deletion failed. Every other cache was still tried. |
| `PullRequestMetadataUnavailable: gh` | The GitHub CLI failed, timed out after 60 s or wrote more than 262144 characters ([PullRequestUpdates.psm1](PullRequestUpdates.md)). |

`Repository` must match `owner/name` with letters, digits, `_`, `.` and `-` only, so it cannot carry a query or another path segment into the request.

## Dependencies and side effects

Imports `PullRequestUpdates.psm1` for `Invoke-QuietPullRequestTool`, the bounded `gh` runner. `-GitHubCommand` replaces it with a script block that receives the argument vector; the tests use it. The only effect is the deletion of remote caches, with `-Apply`. Nothing is written locally and no token is read here.

## Critical review and verdict

- `scripts/lib/PullRequestCaches.psm1:40` fails closed on a cache of another ref. The ref filter is applied by GitHub; if it were ignored, an unchecked loop would delete every cache of the repository.
- `scripts/lib/PullRequestCaches.psm1:86` reads the group from the key alone, so the job that saves a new image needs no list of targets. A family whose name is the start of another, such as `a` and `a-b`, groups a key under the first that matches; each key is grouped once.
- `scripts/lib/PullRequestCaches.psm1:105` counts a failed deletion and continues. A cache evicted between the listing and its deletion fails this way, so the run reports a failure that needs no action; a second run confirms it.
- The page size and the page limit are literals. A pull request with more than 10000 caches needs several runs.

Tests: `test/scripts/unit/lib/PullRequestCaches.Tests.ps1`, with a GitHub CLI double.
- Listing: exact request arguments, the 99, 100 and 203 cache boundaries, a repeated cache, the hundred-page limit, five foreign refs, ten malformed pages, eleven malformed caches, eight refused creation dates and the instants of accepted ones.
- Arguments: seven rejected repositories and two rejected numbers, before any request.
- Deletion: report only, deletion in listing order, `-WhatIf`, an empty pull request, failures that do not stop the loop, and no deletion after a refused listing.
- Superseded families: the newest of each group kept, keys of another shape left alone, renewed caches, id ties, instants, a key matched by two families, report only and `-WhatIf`, rejected and accepted families.
- Two 40-case properties: the deletions are exactly the listed caches, whatever the page count and the failing ids, and exactly the superseded ones of a reference grouping.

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
