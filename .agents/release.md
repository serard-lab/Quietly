---
kind: facet
scopes: **
facets: release, git
---
# Releases: versions and tags

Guide: [preview releases](../docs/README-preview-releases.md). What happens after the tag: [publication](publication.md).

## Recommended path: New-QuietRelease.ps1, over Invoke-QuietRelease.ps1

```powershell
pwsh -NoProfile -File scripts/New-QuietRelease.ps1 -Version <version> -Preview next -WhatIf # version, minimums, flow
pwsh -NoProfile -File scripts/Invoke-QuietRelease.ps1 -WhatIf # local-only preview
pwsh -NoProfile -File scripts/Invoke-QuietRelease.ps1 -Merge # one confirmation, then the whole flow
pwsh -NoProfile -File scripts/Invoke-QuietRelease.ps1 -Resume # after an interruption
```

- `scripts/Test-NextVersion.ps1 -Version <version>` proves first that the dependents still install and load: [its doc](../docs/scripts/Test-NextVersion.md).
- After one confirmation it runs the whole flow, from the `release/<components>-<version>-<UTC>` branch and its PR to the tags on the merge commit: [its doc](../docs/scripts/Invoke-QuietRelease.md). It merges only with `-Merge` and a green required check, never with `--admin`.
- Every effect is recorded `Pending` before and `Confirmed` after, in `artifacts/releases/<id>/release-flow.json`.
- An interruption (Ctrl+C), a failure or a timeout leaves an `Interrupted` or `Unknown` receipt. `-Resume` reconciles the remote state before acting.
- `release/*` version commits are reserved for this script. It creates its own PR explicitly, as part of the confirmed release.

## One module: New-QuietPreviewTag.ps1

```powershell
pwsh -NoProfile -File scripts/New-QuietPreviewTag.ps1 -Version <version> -WhatIf # local-only, writes nothing
```

- `-Version` selects the checked commit, tag and push mode for exactly one discovered module. Several modules or All fail with `PreviewTagRequiresOneModule`: use `Invoke-QuietRelease.ps1`.
- An existing tag is rejected before any edit. No force, replacement or retry.
- The release never pushes a branch. Version edits are committed, without tags, only on a work branch, and reach `develop` through a PR.
- Tags are created on a commit already contained in the remote delivery branch (`-DeliveryBranch`, `develop` by default).
- Preview counters, `-NoCommit`, `-NoPush`, `-PushTag` and the receipts: [its library doc](../docs/scripts/lib/New-QuietPreviewTag.md).

## Version rules

| Rule | Example |
| --- | --- |
| a publication tag matches the source numeric version and prerelease suffix exactly | `Quietly/v0.2.0-preview` |
| module versions are independent | Core and Git release separately |
| no minor bump for a new build | keep the numeric version, increment the preview counter |
| no version below a declared minimum: `scripts/New-QuietRelease.ps1` lowers each one in the release commit | `-Version 0.0.1 -Preview ''` |
| no dot-separated prerelease label | `preview2`, not `preview.2` |

- `release-tags.yml` validates independent module versions and annotated batches, and refuses a tag whose commit `develop` of origin does not contain.
- Package names, source manifests in CI and published identities: [publication](publication.md).

## Before a release

- Execute the full required qualification matrix for the delivered revision: see [qualification](qualification.md).
- A green PR authorizes no tag: see [conduct](conduct.md).
- Do not add unreleased-version annotations to documentation: see [documentation](documentation.md).
