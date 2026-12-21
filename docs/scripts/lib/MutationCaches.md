# MutationCaches.psm1

<!-- script-source:begin -->
Source file: [`lib/MutationCaches.psm1`](../../../scripts/lib/MutationCaches.psm1)
<!-- script-source:end -->

## Purpose and usage

Reads the script mutation caches out of a GitHub Actions cache listing and measures how they repeat. [Measure-MutationCaches.ps1](../Measure-MutationCaches.md) is its entry point. Import is inert.

| Export | Contract |
| --- | --- |
| `ConvertFrom-QuietMutationCacheKey -Key` | `{Os, Target, Run, Attempt}` of one script mutation cache key, or nothing for any other key. |
| `ConvertFrom-QuietMutationCacheListing -Json` | The script mutation entries of a listing, in listing order: `{Os, Target, Run, Attempt, Ref, Bytes, Created}`. `Created` is a UTC `DateTimeOffset`. |
| `Read-QuietMutationCacheListing -Path` | The same entries, from a saved listing: a full path, strict UTF-8, at most 16 MiB. |
| `Measure-QuietMutationCaches -Entry [-Top]` | The report: totals over every group, and the `Top` groups with the most entries (10 by default, 1 to 100000). |

Two key forms are read. Both end with the run and the attempt:

| Form | Example |
| --- | --- |
| current | `serard-lab-quietcli-script-mutation-Linux-batch-03-48991936662-1` |
| before the repository prefix | `Linux-quietcli-script-mutation-CiImpact-48991936662-1` |

`tooling-ci.yml` saved one cache per batch of targets, so `Target` holds the batch name (`batch-01` to `batch-12`) for the last caches it saved; it now uploads seed artifacts instead. It holds a target name for the caches saved while each target had its own job.

The match is case-sensitive and covers the whole key. The run has at most 18 digits and the attempt at most 9, without a leading zero. The target is everything between the operating system and the run, so a target name may contain dashes and dots.

A listing is one page of `GET /repos/{owner}/{repo}/actions/caches` (an object with an `actions_caches` array) or an array of such pages. Entries of other caches are skipped without a look at their other fields. A script mutation entry needs a non-empty text `ref`, an integer `size_in_bytes` of at least 0, and a `created_at` such as `2026-12-12T17:10:40.766547Z`: UTC, with at most seven fraction digits.

| Error | Cause |
| --- | --- |
| `MutationCacheListingMissing` | The path is not an existing file. |
| `MutationCacheListingInvalid: file` | The file is larger than 16 MiB. |
| `MutationCacheListingInvalid: encoding` | The file is not UTF-8. |
| `MutationCacheListingInvalid: json` | The text is empty, is not JSON, or nests deeper than a listing. |
| `MutationCacheListingInvalid: page` | A page is not an object with an `actions_caches` array. |
| `MutationCacheListingInvalid: entry` | An entry is not an object with a text `key`, or a script mutation entry has a missing or malformed `ref`, `size_in_bytes` or `created_at`. |

The measure groups the entries by target or batch, operating system and ref, with exact case. Within a group the entries are ordered by creation time, then run, then attempt. `SameSizeAsPrevious` counts the entries whose size equals the size of the entry before them. The listed groups are ranked by number of entries; equal groups keep the ordinal order of target, operating system and ref. The report does not depend on the order of the listing.

## Dependencies and side effects

PowerShell and .NET only. `Read-QuietMutationCacheListing` reads one file. Nothing is written, no process starts and no network is used.

## Critical review and verdict

- `scripts/lib/MutationCaches.psm1:14` accepts any text as a target. A target whose name ends with `-<digits>` is read back correctly only because the run and the attempt are the last two numbers of the key.
- `scripts/lib/MutationCaches.psm1:45` keeps dates as text and parses them with the invariant culture, so the host culture and time zone cannot change a creation time.
- The prefix `serard-lab-quietcli-script-mutation-` is written here and in `tooling-ci.yml`. A change of the workflow key needs the same change here; `ToolingCi.Tests.ps1` pins the workflow side.
- Size equality is a heuristic: see the [entry point review](../Measure-MutationCaches.md).

Tests: `test/scripts/unit/lib/MutationCaches.Tests.ps1`.
- Keys: a table of both forms, a table of 24 rejected keys, a 200-case round trip in both forms and a 300-case fuzz that never throws and names only keys that rebuild exactly.
- Listings: one page and several pages, skipped caches, the accepted date forms, and one table per error code (5 `json`, 9 `page`, 6 + 21 `entry`), plus a 60-case round trip over generated pages.
- Files: the exact 16 MiB bound, bytes that are not UTF-8, a missing file and a directory.
- Measure: creation order against listing order, the tie-breaks, exact-case grouping, names that only join to the same text, ranking, `Top` bounds, sums past 32 bits, and an 80-case property on order independence and totals.

Verdict: pure parsing and counting with coded errors, covered by its mutation target at 100 %.

<!-- script-contract:begin -->
## Execution contract

Purpose: Splits the GitHub cache key of one script mutation job into operating system, target or batch, run and attempt.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
