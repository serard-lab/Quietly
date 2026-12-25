---
kind: scope
scopes: .github/workflows/**, docs/ci/github/**
facets: ci, rac, documentation, security
---
# GitHub workflows

Index: [workflow entry point](../docs/ci/github/README.md). Model: [ci](ci.md).

## Changing a workflow (RAC-WF-001)

Every change to `.github/workflows/*.*` requires a review of its matching `docs/ci/github/script-<basename>.md` and an update of the source SHA-256 receipt in that doc.

```powershell
# after editing .github/workflows/ci.yml and reviewing docs/ci/github/script-ci.md
pwsh -NoProfile -File scripts/Sync-GitHubWorkflowsReadme.ps1 -Apply   # job and dependency graphs, index
pwsh -NoProfile -File scripts/Test-GitHubWorkflowDocs.ps1             # gate
```

- `Sync-GitHubWorkflowsReadme.ps1 -Apply` regenerates the job and dependency Mermaid blocks and the workflow entry point. It never authors a missing doc and never refreshes a reviewed receipt.
- `Test-GitHubWorkflowDocs.ps1` blocks missing or stale contracts and graph or index drift. `-NoGitHubWorkflowDocsCheck` reports its omission.
- Deliver workflow changes through a pull request and the required CI. Never bypass a check or use a CI-skip commit directive.

## Workflows

| Workflow | Role |
| --- | --- |
| `companions-ci.yml` | single PR and develop entry point; plans and qualifies affected groups |
| `ci.yml` | shared manual and reusable implementation |
| `linux-images.yml` | reusable; one image handoff per native Linux RID |
| `shared-build.yml` | reusable; the only place that compiles product code, once per runner OS and run, every variant included |
| `tooling-ci.yml` | script tests and mutation of `scripts/`, once, outside the product matrix; never a product job |
| `scripts-docs-check.yml`, `scripts-docs-apply.yml` | check registry and script docs |
| `sync-credits-check.yml`, `sync-credits-apply.yml` | credits |
| `release-tags.yml` | validates independent module versions and annotated batches |
| `publish-psgallery.yml` | packages after All; publishes only on a module tag |
| `quietly-readytorun.yml` | ReadyToRun A/B benchmark, outside develop qualification |
| `pr-cache-cleanup.yml` | deletes the caches of a pull request, and the mutation seeds of its runs, when it closes |

## Execution

- Windows uses native runners and needs no container runtime.
- Every Windows job runs `Enable-WindowsSymbolicLinks.ps1` right after the pinned host, through `setup-powershell` or its own step. `WorkflowHygiene.Tests.ps1` checks it.
- No job compiles product code but `shared-build.yml`. A job that needs the engine names the calling job in its `needs` and installs its artifact with `load-ci-build`. Only the mutants of a mutation campaign compile elsewhere. `CompanionsCi.Tests.ps1` checks it.
- Each Linux row verifies the ReadyToRun distribution of its tested RID, then runs the suites through `Invoke-GitHubCi.ps1` with the producer image loaded into the runner's Docker daemon. Check the actual host and guest RID. No Podman is required.
- GitHub execution jobs initialize their Docker preset after checkout: see [environment](environment.md). A job that also needs the resource archives and the stable host uses `./.github/actions/bootstrap` instead of the three steps.
- The four native Linux targets are named once, by `Get-GitHubCiLinuxMatrix`. A workflow reads them from `Select-GitHubCiMatrix.ps1 -TargetsOnly`, never from a literal matrix.
- Pass `-SkipTty` through the Windows, container and packaging launchers: see [native-pty](native-pty.md).
- Name a runner image by version (`ubuntu-26.04`, `windows-2025`), never `-latest`. A new image is a reviewed change.
- A job that may be skipped by design skips every job that needs it, directly or not. Each of those jobs names the results it accepts: `!cancelled()`, then the result of every job it needs.
- Every job with a runner sets `timeout-minutes`. A pull request workflow sets `concurrency` and cancels only its own older pull request runs.
- A job of a reusable workflow asks for no permission that a caller does not grant, even a skipped job: GitHub fails the run before it starts. `WorkflowHygiene.Tests.ps1` checks every call.
- A script reads a context value from an `env:` variable, never from a `${{ }}` expression inside `run:`.
- `a && b || c` yields `c` when `b` is falsy (`false`, `0`, `''`, `null`): negate the condition, as in `!inputs.mutation_parallel && 1 || 0`. `WorkflowHygiene.Tests.ps1` checks it.
- `setup-dotnet` jobs read `global.json`; never duplicate an SDK literal. They never set `cache`: NuGet packages go through the `cache-nuget` action.

## Cache keys and artifact names

Names, the 10 GiB of the repository and what goes into an artifact instead: [caches](caches.md).

## Qualification gate

- The gate waits for Windows, Linux and performance evidence, and for Core built without the Git companion (`core-independence`) when the suite declares Core evidence.
- The reusable workflow exposes `qualified_sha` only after the gate passes.
- Gallery publication requests All, requires a successful result with `qualified_sha` equal to `github.sha`, and checks out that exact revision.
- No previous revision's success qualifies a new delivery.

## Publication rights

- Only the upstream develop workflow publishes images to GHCR. Never publish from a pull request.
- Module publication is explicit-tag-only. PRs, branches, forks and manual dispatch never publish a module.
- A reusable workflow declares each secret it reads under `on.workflow_call.secrets`, and its caller passes it by name, never with `secrets: inherit`. A secret of the called job's environment is no exception: left out, it is an empty string there, with no error. `WorkflowHygiene.Tests.ps1` checks both sides.

```yaml
# release-tags.yml, job release: the value comes from the psgallery environment of the called publish job
secrets:
  PSGALLERY_API_KEY: ${{ secrets.PSGALLERY_API_KEY }}
```

- Credentials: see [security](security.md).
