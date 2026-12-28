# New-CiImpactPlan.ps1

<!-- script-source:begin -->
Source file: [`New-CiImpactPlan.ps1`](../../scripts/New-CiImpactPlan.ps1)
<!-- script-source:end -->

Plans CI for an immutable Base/Revision pair using the complete `git diff --no-renames --name-only -z` path set. Native orchestration uses Ci.Process. With an output path, it writes `artifacts/ci-plan/plan.json`, `artifacts/ci-plan/impact.md` and the job outputs.

Use `-MarkdownPath` to write a standalone Markdown forecast, independently of the standard job outputs and report bundle. Relative paths are resolved from `-WorkspaceRoot`. In revision mode, `-SourceRoot` optionally selects a materialized tree of the specified revision for reading definitions while Git history remains in `-WorkspaceRoot`. [Automatic post-commit plan](Commit-Workspace.md)

For both `pull_request` and `push`, the planner selects affected suites from the diff and declared dependencies. A shared input selects every companion and the full tooling. A workflow that a pull request run executes selects every companion and every script test, and starts no mutation campaign of its own (see [Mutation campaigns follow what they read](#mutation-campaigns-follow-what-they-read)). Mixed paths combine their requirements.

Every changed path must fall under a rule of [CiImpact](lib/CiImpact.md#every-path-falls-under-a-rule). A path that no rule names fails the plan with `CiImpactPathUnclassified: <paths>`, before any output or report is written: in GitHub the `plan` job fails, and the required check with it. The planner does not run everything instead, because that would hide the missing rule. Add the rule in `scripts/lib/CiImpact.psm1`, then plan again. The plan that [Commit-Workspace](Commit-Workspace.md) writes after a commit fails the same way, as `CommitWorkspacePlanUnavailable` with this code in its message: the commit exists, and the rule goes into the next one, before the push. A local preview (`-WorkingTree`) shows the error before any commit.

With `-Event pull_request`, pass the Markdown description as `-PullRequestBody`. The plan merges the checked options with the mandatory diff scope and exposes the companion campaign matrix. Selecting mutation and profiling for the same companion profiles a single mutation run.

`-Event` remains the public parameter name for revision-based plans, including manual dispatch. The implementation uses a separate internal variable name to avoid colliding with PowerShell's automatic `$Event` variable.

The root and nested `.gitignore` files remain visible in the plan's changed paths and have no effect on job selection. For a working-tree preview, Git still applies its ignore rules when deciding which untracked paths enter the diff.

### Preview the local branch

Use [New-CiImpactPlanFile.ps1](New-CiImpactPlanFile.md) to generate a temporary output file using the merge base with `origin/develop`:

```powershell
./scripts/New-CiImpactPlanFile.ps1 -GetContent
```

To call the planner directly from the repository root, supply the base and select the working tree:

```powershell
$base = git merge-base origin/develop HEAD
$outputs = [IO.Path]::GetTempFileName()
./scripts/New-CiImpactPlan.ps1 -Base $base -WorkingTree -OutputPath $outputs
Get-Content ./artifacts/ci-plan/impact.md -Encoding utf8
Get-Content $outputs -Encoding utf8
```

`-WorkingTree` compares the files on disk with `-Base`. The plan includes branch commits, staged and unstaged differences, and non-ignored untracked files. Git applies `.gitignore`, `.git/info/exclude` and its global excludes to untracked files. Tracked paths remain eligible for selection. The plan exposes `ScriptTests`, `ScriptMutationTargets` and `ScriptTestsRequireBuild`. The preview leaves the Git index alone and writes only its reports and output file.

Pass `-Revision (git rev-parse HEAD)` to plan a committed diff. GitHub uses the PR base SHA and its synthetic merge commit. `-Base` and `-Revision` accept the 40-character SHA-1 and the 64-character SHA-256 object names of Git. `-WhatIf` skips calculation and writes.

Use `-AsObject` to return the same plan object with an omitted or null `-OutputPath`. This skips the job output file, the plan reports and the GitHub step summary. Supplying a path still writes those outputs as before.

```powershell
$plan = ./scripts/New-CiImpactPlan.ps1 -Base $base -WorkingTree -AsObject -OutputPath $null
$plan.ScriptTests
```

Use `-AsYaml` to return the plan as YAML. An omitted or null output path skips file output. An explicit path still receives the GitHub job outputs in their usual format. Choose one of `-AsObject` and `-AsYaml`.

```powershell
./scripts/New-CiImpactPlan.ps1 -Base $base -WorkingTree -AsYaml
```

### Validated calls

Before it writes anything, the planner validates every reusable workflow call that `companions-ci.yml` makes for the plan. It runs [Invoke-ComponentCheck.ps1](Invoke-ComponentCheck.md) `-ValidateOnly` on the planned tree with the arguments of each call, as listed by `Get-QuietCompanionsCiComponentChecks` ([CompanionWorkflows](lib/CompanionWorkflows.md)):

| Call | Arguments |
| --- | --- |
| each product row | `-Suite`, `-QualificationMode full`, `-SolutionPath`, `-SourcePath`, `-TestPath` |
| the grouped smoke, when a companion is smoked | `-Suite SmokeBatch -QualificationMode smoke -SuitesJson` |
| each companion check | `-Suite`, `-Campaign` |

- A rejected call fails the plan with the code of the validation, for example `CompanionProfilePathMismatch: SolutionPath`. No output and no report is written.
- `companions-ci.yml` passes `prevalidated: true` to those calls, whose own validation job is skipped. A draft plan is validated too.
- A local preview runs the same validation. It adds about 0.4 s per call.

Outputs are written once each, in a stable order:

| Output | Content |
| --- | --- |
| `suite`, `run_products`, `matrix` | The product qualification. |
| `run_tooling` | Whether `tooling-ci.yml` runs at all. |
| `image_suites` | JSON array of suites needed by the shared Linux producer. Fully qualified suites contribute their image chains. Selecting ReadyToRun also includes Core. A renewal-only PR selects all declared product image chains, and so does a change to a local action that only the image preparation uses. |
| `renew_image_caches` | `true` when the PR requests a fresh Linux image cache. |
| `run_images` | Whether the shared Linux image job runs: a selected product, ReadyToRun, a cache renewal, or a changed local action that only the image preparation uses (`PrepareImages` of [CiImpact](lib/CiImpact.md)). |
| `run_engine_coverage` | Whether the engine coverage is measured: the plan qualifies Core in full. |
| `run_engine_mutation` | Whether the engine mutation campaign starts: the plan qualifies Core for a reason other than a changed workflow alone, or the PR checks **Engine mutation testing**. |
| `run_shared_build` | A selected product, smoke, benchmark, companion campaign (mutation included), engine mutation campaign or tooling check uses shared compiled binaries. |
| `tooling_requires_build` | Complete tooling or a selected script test needs compiled binaries. |
| `draft` | `true` for a draft pull request (`-Draft`). Every `run_*` flag, and `renew_image_caches`, is then `false`: the selections stay in the outputs and in the report, and no campaign starts. |
| `run_smokes`, `smoke_suites` | The dependent smokes. |
| `script_mutation_no_input_cache` | `true` when the PR asks to rerun selected script mutants and refresh the cache. |
| `script_test_workers` | JSON array of the worker counts that the PR requests for the script tests. `script_tests` is then `all`, and the tooling scope at least `scripts`. |
| `script_mutation_targets`, `script_tests` | `all`, or the compact JSON array of the selected names. |
| `tooling_scope` | `full`, `scripts` or `none`. |

The test file `test/scripts/integration/entrypoints/New-CiImpactPlan.Tests.ps1` runs the script on a fresh Git copy of the working tree. It covers each companion, documentation, script tests, repository scripts, the test runner, script inputs, a shared input, a workflow that a pull request run executes (alone, with a script library and with a Core source), a module directory removed below a companion and below no companion, unclassified paths, manual dispatches, draft pull requests and every parameter rejection. `-Draft` is accepted for a `pull_request` event only (`CiImpactDraftRequiresPullRequest`).

## Repository scripts select only their script tests

Repository scripts (`scripts/**`) and their tests (`test/scripts/**`) select no product, smoke or image work. [CiImpact](lib/CiImpact.md) lists them in `ScriptPaths`, and [ScriptsImpact](lib/ScriptsImpact.md) selects the script test files and mutation targets they reach.

| Plan | `tooling_scope` | `script_tests`, `script_mutation_targets` |
| --- | --- | --- |
| A tooling or shared path, or a manual `Tooling` or `all` dispatch | `full` | `all` |
| Only script paths that reach at least one test or target | `scripts` | A targeted selection, or `all` for shared inputs such as the test runner |
| A script input (`ScriptInputPaths`), such as a workflow, whether a pull request run executes it or not | `scripts` | `all` tests; the targets that a changed script reaches or whose `_inputs` match, or `[]` |
| Only ignored paths, such as `docs/**` | `none` | `[]` |
| A path that no rule names | none: the plan fails with `CiImpactPathUnclassified` | none |

The planner reads the baseline mutation catalogue from Git when that file changes. A comparable addition or edit selects the affected mutation shard and its unit tests. A missing or unusable baseline, or a removed target, retains the shared-input selection. The report records the reason for each selection.

## Mutation campaigns follow what they read

A workflow file holds no code that a mutation campaign judges. A pull request that changes `companions-ci.yml`, or a workflow it calls, therefore gets:

| Campaign | Selection |
| --- | --- |
| products, engine coverage | every companion (`QualificationWorkflowChanged`) |
| script tests | `all`, with coverage: they read every workflow |
| script mutation | the targets that the changed scripts of the same diff reach, and those whose `_inputs` name the workflow. `tooling-ci.yml` deals them into their batches, and a batch without a selected target gets no job |
| engine mutation | none, unless another changed path selects Core, or the PR checks **Engine mutation testing** |

`WorkflowSuites` of [CiImpact](lib/CiImpact.md) names the companions that the workflow alone selected. The engine campaign is left out when `Core` is one of them. `tooling-ci.yml` itself keeps the full tooling.

## Manual dispatch

With `-Event workflow_dispatch`, the plan reads no diff, and `-Base` is rejected. `-Suite` is a list of companion names or `Tooling`, as items or comma-separated, or `all`. [Get-QuietCiDispatchImpact](lib/CiImpact.md#manual-dispatch) turns it into a full qualification of those companions, with smokes of their dependents and without distribution. `Tooling` adds the full tooling campaign, and `all` selects every companion plus the full tooling. The report records `Base: manual-dispatch`.

`companions-ci.yml` passes its `suites` input, which defaults to `all`. To qualify every companion on a pushed branch, run this from the workspace root:

```powershell
./scripts/Invoke-RemoteWorkflow.ps1 -Repository serard-lab/Quietly -Workflow companions-ci.yml -Ref <branch>
```

For a subset such as `Core,Git`, or `Tooling` after a change to qualification scripts, use the **Run workflow** form of *Quietly Companions* in GitHub Actions. [Invoke-RemoteWorkflow](Invoke-RemoteWorkflow.md) exposes no workflow inputs.

| Rejection | Cause |
| --- | --- |
| `CiImpactDispatchTakesNoBase` | `-Base` with `workflow_dispatch` |
| `CiImpactBaseRequired` | `pull_request` or `push` without `-Base` |
| `CiImpactSuiteRequiresDispatch` | `-Suite` outside `workflow_dispatch` |
| `CiImpactOutputPathRequired` | An omitted or empty output path without `-AsObject` or `-AsYaml` |
| `CiImpactOutputFormatConflict` | Both `-AsObject` and `-AsYaml` |
| `CiDispatchSuiteRequired`, `CiDispatchSuiteUnknown: <name>` | an empty or unknown selection |
| `CiImpactPathUnclassified: <paths>` | a changed path that no rule of the planner names |

Every rejection happens before any output is written.

## Critical review and verdict

scripts/New-CiImpactPlan.ps1:1 fails on incomplete/failed diffs instead of claiming no changes. Both rename sides remain visible. WhatIf performs no native/network/filesystem work. No branch protections or publications are changed. Zero/deleted bases fail rather than silently skipping qualification; normal develop updates use an existing before commit.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [CiImpact.psm1](lib/CiImpact.md), [Common.psm1](lib/Common.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Writes an explained selective PR/develop CI plan from the complete Git diff and XML dependencies.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/New-CiImpactPlan.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

## Pull request body

Pass the raw description with `-PullRequestBody` to include its checked options. This parameter also works in `-WorkingTree` mode. See [the checklist contract](../README-pull-request-ci.md).

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
