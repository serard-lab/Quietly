---
kind: facet
scopes: **
facets: ci, qualification
---
# Continuous integration: planning and qualification

Guides: [pull request CI](../docs/README-pull-request-ci.md), [execution model](../docs/ci/execution-model.md). Workflow files: [workflows](workflows.md). Images: [ci-images](ci-images.md). What hosted CI excludes, and how an exclusion is recorded: [qualification](qualification.md).

## Local and hosted

| | Local work branch | GitHub |
| --- | --- | --- |
| runs | shared manifest, source and documentation checks; dependency integrity contracts | required PR, develop and release qualification |
| companion suites | not required, not started automatically | full, unfiltered, for the claimed scope |
| counts as | a checkpoint, not qualification evidence | qualification, when complete |

- Local campaigns need a request, and mutation stays in CI: see [testing](testing.md).

## The impact plan

`companions-ci.yml` is the single PR and develop entry point. It plans from:

- the complete diff;
- XML `PackageReference` and `ProjectReference` declarations;
- inherited props and targets;
- semantic central package changes.

Then:

- An affected group is qualified once. Dependency smokes run for its runtime consumers.
- Every changed path falls under a rule of `Get-QuietCiImpact`. A path that no rule names fails the plan with `CiImpactPathUnclassified`: add its rule in `scripts/lib/CiImpact.psm1`, never a fallback that qualifies everything.
- A file that every qualification job reads (an action, an image recipe, a pin) selects every companion and the full tooling.
- `.wsl/**` and a workflow select every script test and no product. A workflow that a pull request run executes adds every companion, never a mutation campaign: see [workflows](workflows.md).
- A file removed with its module needs no rule: below `src/<Companion>/` it selects that companion, below another `src/<group>/` everything.
- Repository scripts (`scripts/**`, `test/scripts/**`) select only the script tests and script mutation targets they reach (`ScriptsImpact.psm1`).
- `New-CiImpactPlan.ps1` writes one matrix row per fully qualified suite. `companions-ci.yml` passes each row to the shared `ci.yml`.
- Suite order and the independence of Core: see [workspace](workspace.md).

After a commit, report `artifacts/plan.md`, and regenerate it when it is missing or stale: see [git](git.md).

## Pull requests and develop

- A PR qualifies the affected products and their required profiling.
- A shared change additionally requires `tooling-ci.yml` once, outside the product matrix.
- Develop recomputes the selective plan from its push diff.
- PR and develop impact receipts describe their exact selected scope. Neither they nor develop tree evidence authorize publication: see [publication](publication.md).
- A PR may reuse the green result of an earlier run of the same job context when the PR selection rules select nothing it depends on: [Invoke-CiResultCache](../docs/scripts/Invoke-CiResultCache.md).
  - Report a reused result as reused, with its run, never as run. Its gate withholds `qualified_sha`.
  - Develop, manual and release runs never reuse.
  - Automatic script coverage can retain intact groups after an edit of a measured library or a script test; any other changed path measures everything. Rerun every group that hit a changed library. Require the complete inventory and the merged threshold.
  - Native PR hosts remove proven batches before scheduling. Require all reports even for an empty matrix. Engine coverage reuses only verified points of the same host.

## Manual qualification

After a change that only touches repository scripts, qualify companions with a manual `companions-ci.yml` run. Ask before a dispatch.

```powershell
pwsh -NoProfile -File scripts/Invoke-RemoteWorkflow.ps1 -Repository serard-lab/Quietly -Workflow companions-ci.yml -Ref <branch>
```

| `suites` input | Runs |
| --- | --- |
| companion names | those companions |
| `Tooling` | the full tooling |
| `all` (default) | everything |

## Suites

- `Core`, `Git`, `Vagrant` come from the declared test companions; `All` is an execution mode: see [workspace](workspace.md).
- `-Suite Git` is the Git-only development check; `-Suite All` runs every companion. The command: [testing](testing.md).

## Following a run

```powershell
pwsh -NoProfile -File scripts/Watch-GitHubRun.ps1 -RunId <run-id>
```

- Follow the existing GitHub Actions run of the pushed revision through its final result. A red run: [diagnose-ci](diagnose-ci.md).

## Required check

- The required check is `Quietly required CI`. It must pass on the exact SHA that is merged.
- The first job of a run, `source-checks`, runs the whole check registry: a stale document, receipt or contract stops the run before any campaign. Run `scripts/Invoke-WorkspaceChecks.ps1` before pushing.
- A title-only edit of a pull request starts no work: its run skips every job, cancels nothing and reports neither check. Editing the description, or the base, replans.
- A reusable call passes `prevalidated: true` only when the plan job of its workflow ran the same `Invoke-ComponentCheck.ps1 -ValidateOnly` on the same checkout. `Get-QuietCompanionsCiComponentChecks` lists those calls; add a call there before skipping its validation.
- A draft pull request runs no job in any workflow. Its companions run reports `Quietly draft CI`, skipped, never the required check: check the CI options, then mark the pull request ready for review to plan and qualify it.

## Qualification gate

- The gate waits for Windows, Linux and performance evidence, and for Core built without the Git companion (`core-independence`) when the suite declares Core evidence.
- The reusable workflow exposes `qualified_sha` only after the gate passes.
- Gallery publication requests All, requires a successful result with `qualified_sha` equal to `github.sha`, and checks out that exact revision.
- No previous revision's success qualifies a new delivery.
