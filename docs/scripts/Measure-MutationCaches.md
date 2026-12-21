# Measure-MutationCaches.ps1

<!-- script-source:begin -->
Source file: [`Measure-MutationCaches.ps1`](../../scripts/Measure-MutationCaches.ps1)
<!-- script-source:end -->

## Purpose and usage

Answers one question about the hosted script mutation caches: does each run save a cache that differs from the previous one, or does it store the same content again? Each shard of [tooling-ci.yml](../ci/github/script-tooling-ci.md) saved its cache under a key unique to the run and attempt, so the key cannot tell. The size can: two caches of different sizes hold different content.

The workflow no longer saves these caches: a batch now carries its report as an artifact, a seed that [Select-MutationSeed.ps1](Select-MutationSeed.md) selects. The script still reads listings saved before.

The script reads a saved listing of the repository caches. It never calls GitHub. Save the listing first:

```powershell
gh api --paginate --slurp 'repos/<owner>/<repository>/actions/caches?per_page=100' > artifacts/caches.json
pwsh -NoProfile -File scripts/Measure-MutationCaches.ps1 -Path artifacts/caches.json
(pwsh -NoProfile -File scripts/Measure-MutationCaches.ps1 -Path artifacts/caches.json -Top 100).Targets | Format-Table
```

| Options | Behavior |
| --- | --- |
| `Path` | Saved JSON listing: one page of `GET /repos/{owner}/{repo}/actions/caches`, or the array of pages that `gh api --paginate --slurp` writes. Relative to the current location. |
| `Top` | Number of groups listed, from 1 to 100000, 10 by default. The groups with the most caches come first. The totals always cover every group. |

A group is one batch of targets on one operating system within one ref (`refs/heads/develop`, `refs/pull/7/merge`): the caches a restore of that batch can choose from. For a cache saved while each target had its own job, the group is that target.

| Report field | Meaning |
| --- | --- |
| `Entries` | Script mutation caches in the listing. Caches of any other kind are skipped. |
| `Groups` | Number of groups. |
| `SameSizeAsPrevious` | Caches with exactly the size of the cache created before them in their group. Near zero: each run stores new content. Near `Entries - Groups`: runs store the same content again, and a content-addressed key would save space. |
| `DistinctSizes` | Sum over the groups of their distinct sizes. |
| `Bytes` | Total size of the script mutation caches. |
| `Targets` | One row per listed group: `Target`, `Os`, `Ref`, `Entries`, `SameSizeAsPrevious`, `DistinctSizes`, `Bytes`, and the size and creation time of its last cache (`LastBytes`, `LastCreated`). |

Errors are those of [MutationCaches.psm1](lib/MutationCaches.md): `MutationCacheListingMissing`, and `MutationCacheListingInvalid: file`, `encoding`, `json`, `page` or `entry`.

## Dependencies and side effects

Imports only `lib/MutationCaches.psm1`. Reads the listing and writes nothing. `-WhatIf` returns before any import or read. No process, network access or publication occurs: the `gh` command above is yours to run, with your own authentication.

## Critical review and verdict

- An equal size suggests equal content but does not prove it; a different size proves different content. The report is evidence for "each run stores something new", not a measure of exact duplicates.
- The listing shows the caches that exist now. GitHub evicts the least recently used ones past the quota, so an old listing and a new one are not comparable.
- The listing is read whole, up to 16 MiB. A repository holds far fewer entries than that allows.

Tests: `test/scripts/integration/entrypoints/Measure-MutationCaches.Tests.ps1` runs the entry point in a child process on a two-page listing with both key forms. It checks the totals and groups, `-Top`, every error code, the rejected `-Top 0`, and that a real run and a `-WhatIf` run leave the listing directory unchanged.

Verdict: a read-only measurement with a bounded input and coded errors.

<!-- script-contract:begin -->
## Execution contract

Purpose: Measures, per script mutation target or batch, the GitHub Actions caches of a saved listing and those that repeat the size of the previous one.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
