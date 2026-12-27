---
kind: facet
scopes: **
facets: release, git
---
# Releases: versions and tags

Guide: [preview releases](../docs/README-preview-releases.md). What happens after the tag: [publication](publication.md).

## Recommended path: Invoke-QuietRelease.ps1

```powershell
pwsh -NoProfile -File scripts/Invoke-QuietRelease.ps1 -WhatIf          # local-only preview
pwsh -NoProfile -File scripts/Invoke-QuietRelease.ps1 -Merge           # one confirmation, then the whole flow
pwsh -NoProfile -File scripts/Invoke-QuietRelease.ps1 -Resume          # after an interruption
```

After one confirmation it:

1. branches `release/<components>-<version>-<UTC>` from the fetched remote delivery branch;
2. commits the version edits;
3. pushes only that branch and creates its PR;
4. polls the required check (`-PollSeconds`, `-TimeoutMinutes`);
5. merges with a merge commit pinned to the release head, only with `-Merge` and a green check, never with `--admin`;
6. tags the merge commit and pushes only those tags.

- Every effect is recorded `Pending` before and `Confirmed` after, in `artifacts/releases/<id>/release-flow.json`.
- An interruption (Ctrl+C), a failure or a timeout leaves an `Interrupted` or `Unknown` receipt. `-Resume` reconciles the remote state before acting.
- `release/*` version commits are reserved for this script. It creates its own PR explicitly, as part of the confirmed release.

## One module: New-QuietPreviewTag.ps1

```powershell
pwsh -NoProfile -File scripts/New-QuietPreviewTag.ps1 -Version <version> -WhatIf   # local-only, writes nothing
```

- `-Version` selects the checked commit, tag and push mode for exactly one discovered module. Several modules or All fail with `PreviewTagRequiresOneModule`: use `Invoke-QuietRelease.ps1`.
- `NextPreview`, or `Preview` with an explicit null, computes per-package and per-base numeric preview counters from the exact local and remote tags.
- Every real run rejects existing tags before any edit. No force, replacement or retry.
- `-NoCommit` requires matching, clean, committed versions. `-NoPush` skips pushes but still checks the remote.
- The release never pushes a branch. Version edits are committed, without tags, only on a work branch, and reach `develop` through a PR.
- Tags are created on a commit already contained in the remote delivery branch (`-DeliveryBranch`, `develop` by default). `-PushTag` pushes existing local release tags after the same check.
- Selected tag refs are pushed atomically. Partial progress is retained in a metadata receipt.

## Version rules

| Rule | Example |
| --- | --- |
| a publication tag matches the source numeric version and prerelease suffix exactly | `Quietly/v0.2.0-preview` |
| module versions are independent | Core and Git release separately |
| no minor bump for a new build | keep the numeric version, increment the preview counter |
| no dot-separated prerelease label | `preview2`, not `preview.2` |

- `release-tags.yml` validates independent module versions and annotated batches.
- Source manifests are never edited in CI, and a published identity is never overwritten: see [publication](publication.md).
- Derive package names from the root `.psm1` with `Get-ModulePackageName.ps1`: see [publication](publication.md).

## Before a release

- Execute the full required qualification matrix for the delivered revision: see [qualification](qualification.md).
- A commit, a merge or a green PR authorizes no tag. A tag is an explicit, confirmed step.
- Do not add unreleased-version annotations to documentation: see [documentation](documentation.md).
