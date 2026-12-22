---
kind: facet
scopes: **
facets: ci, qualification
---
# Continuous integration: planning and qualification

Guides: [pull request CI](../docs/README-pull-request-ci.md), [execution model](../docs/ci/execution-model.md). Workflow files: [workflows](workflows.md). Images: [ci-images](ci-images.md).

## Local and hosted

| | Local work branch | GitHub |
| --- | --- | --- |
| runs | shared manifest, source and documentation checks; dependency integrity contracts | required PR, develop and release qualification |
| companion suites | not required, not started automatically | full, unfiltered, for the claimed scope |
| counts as | a checkpoint, not qualification evidence | qualification, when complete |

- Ask before launching a full local companion or mutation campaign, unless the user explicitly requested that run.
- A partial, stopped or cancelled run never qualifies a delivery.
- Remote branch protection is a separate repository configuration.

## The impact plan

`companions-ci.yml` is the single PR and develop entry point. It plans from:

- the complete diff;
- XML `PackageReference` and `ProjectReference` declarations;
- inherited props and targets;
- semantic central package changes.

Then:

- An affected group is qualified once. Dependency smokes run for its runtime consumers.
- Unknown shared inputs use an explained conservative fallback.
- Repository scripts (`scripts/**`, `test/scripts/**`) select only the script tests and script mutation targets they reach (`ScriptsImpact.psm1`).
- The PowerShell planner supplies generated product profiles to the shared workflow.
- Core tests stay independent of the real Git business module. All keeps Core-first execution.

```powershell
pwsh -NoProfile -File scripts/New-CiImpactPlan.ps1          # regenerate a missing or stale artifacts/plan.md
```

After a commit, read `artifacts/plan.md` and give the user its link and selected scope: see [git](git.md).

## Pull requests and develop

- A PR qualifies the affected products and their required profiling.
- A shared change additionally requires `tooling-ci.yml` once, outside the product matrix.
- Develop recomputes the selective plan from its push diff.
- PR and develop impact receipts describe their exact selected scope. They never authorize publication.
- Never reuse develop tree evidence to authorize publication: see [publication](publication.md).
- A PR may reuse the green result of an earlier run of the same job context when the PR selection rules select nothing it depends on ([Invoke-CiResultCache](../docs/scripts/Invoke-CiResultCache.md)). Report a reused result as reused, with its run, never as run. Its gate withholds `qualified_sha`; develop, manual and release runs never reuse, nor does a run of every script test, which measures the coverage.

## Manual qualification

After a change that only touches repository scripts, qualify companions with a manual `companions-ci.yml` run.

| `suites` input | Runs |
| --- | --- |
| companion names | those companions |
| `Tooling` | the full tooling |
| `all` (default) | everything |

## Suites

- `Core`, `Git`, `Vagrant` come from the declared test companions; `All` is an execution mode: see [workspace](workspace.md).
- `-Suite Git` is the Git-only development check; `-Suite All` runs every companion.

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite All
```

## Following a run

```powershell
pwsh -NoProfile -File scripts/Watch-GitHubRun.ps1 -RunId <run-id>
```

- Follow the existing GitHub Actions run of the pushed revision through its final result. A red run: [diagnose-ci](diagnose-ci.md).
- Report local planning and actual hosted check results separately.

## Required check

- The required check is `QuietCli required CI`. It must pass on the exact SHA that is merged.
- The first job of a run, `source-checks`, runs the whole check registry: a stale document, receipt or contract stops the run before any campaign. Run `scripts/Invoke-WorkspaceChecks.ps1` before pushing.
- A title-only edit of a pull request starts no work: its run skips every job, cancels nothing and reports neither check. Editing the description, or the base, replans.
- A reusable call passes `prevalidated: true` only when the plan job of its workflow ran the same `Invoke-ComponentCheck.ps1 -ValidateOnly` on the same checkout. `Get-QuietCompanionsCiComponentChecks` lists those calls; add a call there before skipping its validation.
- A draft pull request runs no job in any workflow. Its companions run reports `QuietCli draft CI`, skipped, never the required check: check the CI options, then mark the pull request ready for review to plan and qualify it.
- Never bypass it, never use a CI-skip commit directive.

## Hosted exclusions

Hosted CI excludes native TTY/PTY execution and the standalone native campaigns: see [native-pty](native-pty.md). An exclusion is recorded as excluded, never as successful: see [qualification](qualification.md).
