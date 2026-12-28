---
kind: scope
scopes: .github/workflows/**, docs/ci/github/**
facets: ci, rac, documentation, security
---
# GitHub workflows

Index: [workflow entry point](../docs/ci/github/README.md). Model, required check and qualification gate: [ci](ci.md). Cache keys, artifact names and the 10 GiB of the repository: [caches](caches.md).

## Changing a workflow (RAC-WF-001)

1. Edit `.github/workflows/<basename>.yml`.
2. Review its `docs/ci/github/script-<basename>.md` and update the source SHA-256 receipt in that doc. A new workflow gets a new doc, and a row in the table below.
3. Regenerate what derives from the workflows, then run the gate:

```powershell
pwsh -NoProfile -File scripts/Sync-GitHubWorkflowsReadme.ps1 -Apply # job and dependency graphs, index
pwsh -NoProfile -File scripts/Export-GitHubWorkflowMap.ps1 -OutputPath docs/README-github-workflows-diagrams.md
pwsh -NoProfile -File scripts/Test-GitHubWorkflowDocs.ps1 # gate
```

4. Assert the new structure in the workflow tests under `test/scripts/integration/workflows/`.

- Add no planner rule for a workflow: one that `companions-ci.yml` calls, directly or not, selects every companion and the script tests, any other selects the script tests.
- A changed workflow starts no mutation campaign: script mutation follows the scripts of the diff, engine mutation [what its campaign reads](engine-qualification.md). To run an edited mutation job, check its box in the pull request.
- The shared check registry runs in `source-checks` of `companions-ci.yml` only.
- `Sync-GitHubWorkflowsReadme.ps1` never authors a missing doc and never refreshes a reviewed receipt.
- `Test-GitHubWorkflowDocs.ps1` blocks missing or stale contracts and graph or index drift. `-NoGitHubWorkflowDocsCheck` reports its omission.
- Deliver the change through a pull request and the required CI: see [git](git.md).

## Workflows

| Workflow | Role |
| --- | --- |
| `companions-ci.yml` | single PR and develop entry point; plans and qualifies affected groups |
| `ci.yml` | shared manual and reusable implementation |
| `linux-images.yml` | reusable; one image handoff per native Linux RID |
| `shared-build.yml` | reusable; the only place that compiles product code, once per runner OS and run, every variant included |
| `workspace-component-ci.yml` | reusable; build and smoke of one component, or of an explicit smoke batch |
| `tooling-ci.yml` | script tests and mutation of `scripts/`, once, outside the product matrix; never a product job |
| `scripts-docs-check.yml` | checks the tracked workflow map when a workflow, an action, a script or one of their docs changes |
| `scripts-docs-apply.yml` | manual; regenerates the scripts index and pushes it |
| `sync-credits-check.yml`, `sync-credits-apply.yml` | manual; check, or write and push, the credits |
| `release-tags.yml` | validates independent module versions and annotated batches; refuses a tag whose commit `develop` does not contain |
| `publish-psgallery.yml` | packages after All; publishes only on a module tag |
| `preview-psgallery.yml` | manual; preview artifacts after full qualification, never a Gallery publication |
| `qualification.yml` | manual; full Git qualification on a self-hosted runner |
| `packages-update.yml` | manual; reports the NuGet updates and writes them only on request |
| `quietly-readytorun.yml` | ReadyToRun A/B benchmark, outside develop qualification |
| `pr-cache-cleanup.yml` | deletes the caches of a pull request, and the mutation seeds of its runs, when it closes |

## Execution

- Windows uses native runners and needs no container runtime.
- How a job prepares its host, its Docker preset and, on Windows, symbolic links: [actions](actions.md).
- No job compiles product code but `shared-build.yml`. A job that needs the engine names the calling job in its `needs` and installs its artifact with `load-ci-build`. Only the mutants of a mutation campaign compile elsewhere. `CompanionsCi.Tests.ps1` checks it.
- How a Linux row loads its image and runs the suites: [ci-images](ci-images.md).
- The four native Linux targets are named once, by `Get-GitHubCiLinuxMatrix`. A workflow reads them from `Select-GitHubCiMatrix.ps1 -TargetsOnly`, never from a literal matrix.
- Pass `-SkipTty` through the Windows, container and packaging launchers: see [native-pty](native-pty.md).
- Name a runner image by version (`ubuntu-26.04`, `windows-2025`), never `-latest`. A new image is a reviewed change.
- A job that may be skipped by design skips every job that needs it, directly or not. Each of those jobs names the results it accepts: `!cancelled()`, then the result of every job it needs.
- Every job with a runner sets `timeout-minutes`. A pull request workflow sets `concurrency` and cancels only its own older pull request runs.
- A job of a reusable workflow asks for no permission that a caller does not grant, even a skipped job. `WorkflowHygiene.Tests.ps1` checks every call.
- A script reads a context value from an `env:` variable, never from a `${{ }}` expression inside `run:`.
- `a && b || c` yields `c` when `b` is falsy (`false`, `0`, `''`, `null`): negate the condition, as in `!inputs.mutation_parallel && 1 || 0`. `WorkflowHygiene.Tests.ps1` checks it.
- `setup-dotnet` jobs read `global.json`; never duplicate an SDK literal. They never set `cache`: NuGet packages go through the `cache-nuget` action.

## Secrets and publication rights

- Who may publish what, and from where: [security](security.md).
- A reusable workflow declares each secret it reads under `on.workflow_call.secrets`, and its caller passes it by name, never with `secrets: inherit`. A secret of the called job's environment is no exception. `WorkflowHygiene.Tests.ps1` checks both sides.

```yaml
# release-tags.yml, job release: the value comes from the psgallery environment of the called publish job
secrets:
  PSGALLERY_API_KEY: ${{ secrets.PSGALLERY_API_KEY }}
```
