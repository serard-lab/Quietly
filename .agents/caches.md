---
kind: facet
scopes: .github/workflows/**, .github/actions/**
facets: caches, ci
---
# Caches and artifacts of the workflows

Workflow rules: [workflows](workflows.md). Composite actions: [actions](actions.md).

## Names

- Every cache key, restore key, artifact name and artifact pattern starts with `serard-lab-quietly-`. `CompanionsCi.Tests.ps1` checks every workflow and action.
- A key names its content, never a commit or a run, unless each run really produces new content (incremental analysis caches, and the job result caches of `result-cache-use` and `result-cache-save`).
- The shared build is keyed by `hashFiles` alone. Its patterns must cover every compile input the build manifests verify; the same test compares them with the real closure.

## The 10 GiB of the repository

GitHub keeps 10 GiB of caches per repository and evicts the least recently used ones past it. One image change of a pull request saves about 1.5 GB per native Linux target.

- A pull request keeps only its newest BuildKit cache and image archive per target: the `companions-ci.yml` job `image-caches` runs `Remove-PullRequestCaches.ps1 -SupersededFamily` after the image preparation.
- A closed pull request loses every cache of its scope: `pr-cache-cleanup.yml`.
- State that a later run must find goes into an artifact, never a cache. A script mutation batch uploads its previous report as `serard-lab-quietly-script-mutation-seed-<os>-<batch>`, and the next run selects one with `Select-MutationSeed.ps1`: of its own branch, else of the base or default branch of this repository. An engine mutation batch finds its previous report, `serard-lab-quietly-engine-mutation-<os>-batch<n>`, the same way.

```powershell
pwsh -NoProfile -File scripts/Remove-PullRequestCaches.ps1 -Repository owner/repository -Number 7 -SupersededFamily serard-lab-quietly-buildkit-v2,serard-lab-quietly-ci-archive-v1   # report only
```

- Before changing a cache key to save space, measure what the runs really store: `Measure-MutationCaches.ps1` reads a saved cache listing and counts the caches that repeat the previous size ([doc](../docs/scripts/Measure-MutationCaches.md)).
