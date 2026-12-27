# companions-ci.yml

<!-- workflow-source-sha256: 3CA5BF8F8C5D4FACA71BFBC44454523DC2C8B5EB3A92E3A7A30EE0D18F28651D -->

## Purpose

One automatic PR/develop entry point reads the complete diff and publishes the package/project/companion/action reason chain. A matrix runs full qualification only for selected groups; a grouped Windows/Linux smoke checks runtime dependents. Source checks run every workspace check before any campaign. Tooling runs when selected. The final check remains exactly Quietly required CI, required by release automation; the run of a draft pull request skips every job and reports Quietly draft CI, skipped, instead, and the run of a title-only edit skips every job and reports neither. Missing prior merge evidence never broadens a targeted change to All; a declared shared input qualifies everything with its reason, a file that only scripts read selects the script tests, and a changed path that no rule of the planner names fails the `plan` job with `CiImpactPathUnclassified`, and the required check with it: see [CiImpact](../../scripts/lib/CiImpact.md#every-path-falls-under-a-rule).

## Triggers

Every pull request and develop push. The planner selects work from the complete diff. A change limited to repository scripts (`scripts/**`, `test/scripts/**`) runs only the script tests and the script mutation targets it reaches:
- `tooling-only`, shown as *Development & Infrastructural scripts* before each of its jobs, calls `tooling-ci.yml` with `scope: scripts` and the planned `script_tests`, `script_test_workers` and `script_mutation_targets`;
- products, smokes and images are skipped;
- `source-checks` still runs every workspace check. It is the only job of a pull request or develop push that does: `scripts-docs-check.yml` checks the workflow map alone, and `sync-credits-check.yml` is manual.

A pull request is replanned when it is opened, reopened, updated, edited or marked ready for review. While it is a draft, its CI options can be checked without starting anything:
- no job runs: `source-checks` and `plan` skip a draft, and every other job needs `plan`;
- the final job is skipped under the name `Quietly draft CI`. The required check `Quietly required CI` is never reported for a draft run, skipped or not, so a draft revision cannot look qualified;
- **Ready for review** starts a new run on the same revision, which plans the pull request, runs the selected campaigns and reports the required check.

The planner still accepts `-Draft` and then reports `Draft pull request: no campaign below starts until it is ready for review.`, with every campaign turned off and a receipt that records `QualificationMode: draft`: a local preview of a draft shows what its ready run will start.

An edit replans the pull request when it changes the description, which holds the CI options, or the base branch. A title-only edit changes no input of the plan:
- its run takes a concurrency group of its own, so it cancels nothing: the run in progress for the same revision continues;
- `source-checks` and `plan` are skipped, and every other job with them. The final job is skipped under the name `Quietly unchanged CI`: a skipped job named `Quietly required CI` would count as a passed required check;
- the run concludes `skipped`. The scripted merge ignores such a run and reads the evidence of the latest run that executed: see [PullRequestCi](../../scripts/lib/PullRequestCi.md).

A description edit that changes no option still replans: the workflow cannot compare options before the run starts.

A manual `workflow_dispatch` on any branch takes a `suites` input: comma-separated companion names, `Tooling`, or `all` by default.
- It qualifies the named companions in full and reads no diff.
- `Tooling` runs the full tooling workflow: Core without Git, run profiles, every script test with coverage and every script mutation target. Use it after a change to qualification scripts.
- `all` runs every companion plus the full tooling. Dependents of the chosen companions get their usual smoke. On develop, the run also warms and publishes the Linux images. See [New-CiImpactPlan](../../scripts/New-CiImpactPlan.md#manual-dispatch).

## Scripts and effects

The planner supplies a companion-check matrix for requested mutation and profiling. When both options select the same companion, one matrix row profiles its mutation pass. The matrix result is required when the PR selects a pass. Each matrix respects the declared parallelism.

The `source-checks` job runs the whole shared registry of [Invoke-WorkspaceChecks](../../scripts/Invoke-WorkspaceChecks.md), after its preparation: stable host, resource archives, test tools and the ScriptAnalyzer findings cache (`.cache/script-analysis`), which it restores and, as the only job that runs the analyzer, stores under the key of the run. A new findings cache is saved for each run attempt, and the newest one is restored by prefix; each document is keyed by file path, file SHA-256 and analyzer configuration, so an older cache only costs a re-analysis of the edited files, never a stale finding. `cache-test-tools` reuses the pinned Pester, PSScriptAnalyzer and PSMutant archives, and [Initialize-TestTools](../../scripts/Initialize-TestTools.md) re-verifies each SHA-256 before extracting. A stale document, workflow receipt, inventory or contract therefore stops the run in seconds, before any build, image or campaign. The checks apply no documentation and do not build, stage, commit or push; the job has no path filter, so it also covers a change to a Core test source, to `AGENTS.md` or to `.agents/**`. The job runs alongside planning. Measured on hosted runs with warm caches: 13 s for the registry and 25 s for its job (run 49000621245), 27 s for `plan` (run 48713856434). A cold ScriptAnalyzer pass took 116 s locally.

The `plan` job validates, once, every reusable call it selects: each product row, the grouped smoke and each companion check. The planner runs `Invoke-ComponentCheck.ps1 -ValidateOnly` with the arguments of each call before it writes any output, so a rejected profile fails the plan and starts nothing. `products`, `smokes` and `companion-checks` then pass `prevalidated: true`, and the `validate` job of `ci.yml` and `workspace-component-ci.yml` is skipped: one Ubuntu job less per call, and none waited for on the path of each campaign. See [New-CiImpactPlan](../../scripts/New-CiImpactPlan.md#validated-calls).

Selected campaigns wait for successful planning and source checks, so invalid shared inputs stop before costly builds and test campaigns. The generated solutions and companion profiles are workspace checks (`WorkspaceSolutions`, `CompanionWorkflows`) of `source-checks`; their library assertions are Pester tests under `test/scripts`, run by `tooling-only` when scripts change.

The `plan` job also names the four native Linux targets, through `Select-GitHubCiMatrix.ps1 -TargetsOnly`, and passes them to the shared image workflow as `matrix_json`. No workflow repeats those rows: see [GitHubCi](../../scripts/lib/GitHubCi.md).

When the plan selects products, ReadyToRun or image cache renewal, the `images` job calls the shared image workflow once for the run. Four native jobs prepare the selected chains and upload one handoff per RID. `products` and `readytorun` restore or load the identified images. Checking **Renew images caches** forces fresh images and records the option in the CI plan. Registry publication is restricted to upstream develop pushes and dispatches. A failed producer blocks its consumers and fails the required status.

On a pull request from this repository, the `image-caches` job runs after `images`, whatever its result, and deletes the image caches that a newer one replaces: [Remove-PullRequestCaches.ps1](../../scripts/Remove-PullRequestCaches.md) `-SupersededFamily serard-lab-quietly-buildkit-v2,serard-lab-quietly-ci-archive-v1 -Apply`. Each new image of a target saves a BuildKit cache of about 1.5 GB and an archive of about 400 MB under a new content key; without the job, a few image changes fill the 10 GiB of the repository and GitHub evicts the caches other runs still need, such as the script tests' tools. The job holds `actions: write` and checks out the pull request, the only checkout that holds the script before it is merged; a fork's pull request never runs it, since its token cannot delete. It is not a need of `ci-status`: a failed cleanup costs space, not qualification.

The `products` job grants `actions: read` to [ci.yml](script-ci.md), whose tooling call lists the script mutation seed artifacts, besides `contents: read` and `packages: write`.

Product code compiles in two jobs only, once each per run, on a pull request, a push to develop or a manual run alike. Both call [shared-build.yml](script-shared-build.md), which compiles the Release solution or restores it from its content-addressed cache, and uploads one verified archive:

- `build-windows` runs when the plan selects a compiled consumer (`run_shared_build`). Its archive holds every published variant: the six ReadyToRun RIDs, and the six IL engine publications of the benchmark.
- `build-linux` runs when the plan measures the engine coverage (`run_engine_coverage`), for the Linux row of that job.

A pull request reads the caches of its own scope and of develop, so the first run of a pull request whose compile inputs match develop compiles nothing. Product, smoke, tooling, companion campaign, ReadyToRun, engine coverage and engine mutation jobs name the build they install in their `needs`, receive its immutable artifact ID and run only when that artifact exists. Plans containing only source checks skip both builds.

The PR planner publishes plan.json and impact.md with the affected project paths and test scopes. Test runners still qualify the planned suites, host modes and native RIDs. The Git-absent Core copy and the Alpine script tests install and verify the Windows build too; a mutation campaign compiles only its mutants, in their isolated source copies.

When the plan qualifies Core in full (`run_engine_coverage`), the `engine-coverage` job measures the line and branch coverage of the C# engine on `windows-2025` and `ubuntu-26.04` with [Measure-EngineQualification.ps1](../../scripts/Measure-EngineQualification.md). It compiles nothing: each host installs the build of its own system, `build-windows` or `build-linux`, because coverlet instruments only a module whose symbols name sources present on its host. It downloads the pinned coverlet.console by SHA-256, appends its report to the job summary and uploads it as `serard-lab-quietly-engine-coverage-host-<os>`, replaced by a rerun. Each host covers only its own platform branches, so `engine-coverage-report` joins the two reports with `-Merge`: a line or a branch arm counts as covered when one host covered it. It refuses a report of another revision, a host measured twice and a single host, and uploads `serard-lab-quietly-engine-coverage-report-attempt<n>`. On every run that qualifies Core, and on a pull request that checks **Engine mutation testing** without qualifying it (`run_engine_mutation`), `engine-mutation` runs the Stryker.NET campaign of the engine in twenty-four `windows-2025` batches of similar duration (`-Batch <n> -BatchCount 24 -Concurrency 4`), so that each fits its deadline on a four-core runner. When the run measures the coverage, the batches start only once `engine-coverage-report` succeeded; a pull request that asks for the campaign alone has no coverage to wait for. The cases that start the engine as a process start the built Core module and leave its mutants alive without it, so each batch installs the Windows build. A failed or cancelled build starts no batch. Before that setup, a batch looks for the report that the newest run of its branch, else of the base or default branch, uploaded under its name. When that report killed every mutant, its mutants ran at most 30 days ago and no input of the campaign has changed (engine, cases, pins, campaign scripts), the batch writes its own report from it, naming the revision it comes from, and skips the setup and the mutants. A failed lookup runs the batch, and a manual run never reuses a report. Otherwise the batch compiles its mutants from the sources and uploads `serard-lab-quietly-engine-mutation-<os>-batch<n>`, replaced by a rerun. `engine-mutation-report` then merges the twenty-four reports with `-Merge`, refuses a batch of another revision, a missing or repeated batch and a file counted twice, and uploads `serard-lab-quietly-engine-mutation-report-attempt<n>`. `engine-coverage-report`, each batch and `engine-mutation-report` pass `-Target 100`: the coverage report fails when the lines or branches of both hosts joined are under 100 %, a batch and the mutation report when killed mutants are, each after uploading its report. `engine-coverage` reports its host without a target. `ci-status` needs the four jobs: `Quietly required CI` passes only when both coverage hosts, every selected batch and the two merged reports succeed. A coverage under its target therefore skips the batches and fails the required check.

The `ci-status` job prepares the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require.

## Validation and limits

The stable automatic gate requires planning, source checks and every selected job. Skipped scopes are untested, not passed. A smoke/build result is not full product or publication qualification. Full native product runs retain their declared host/RID matrix, profiling policy and explicit TTY/Preview exclusions. Cache hits require source/payload/target verification; partial restores rebuild stale distributions.

Only a hosted run proves that coverlet instruments the build that the Linux runner restored from the cache, and that the branch arm keys of the two hosts match in the merged coverage report, and how long a mutation batch takes. Only a hosted run proves that the campaigns start with their `validate` job skipped. Only a hosted run proves the path of a title-only edit: the `skipped` conclusion of its run, the name of its skipped final job and the untouched run in progress. Local CompanionSmoke reports and the `test/scripts` Pester tests exercise the integration and selection paths. Hosted matrix results must be inspected for the delivered revision. Authored workflow-source-sha256 receipts are reviewed separately from generated YAML and job graphs.

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/companions-ci.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: pull_request, push, workflow_dispatch"]
    job_build_linux["build-linux"]
    job_build_windows["build-windows"]
    job_ci_status["ci-status"]
    job_companion_checks["companion-checks"]
    job_engine_coverage["engine-coverage"]
    job_engine_coverage_report["engine-coverage-report"]
    job_engine_mutation["engine-mutation"]
    job_engine_mutation_report["engine-mutation-report"]
    job_image_caches["image-caches"]
    job_images["images"]
    job_plan["plan"]
    job_products["products"]
    job_readytorun["readytorun"]
    job_smokes["smokes"]
    job_source_checks["source-checks"]
    job_tooling_only["tooling-only"]
    job_plan --> job_build_linux
    job_source_checks --> job_build_linux
    job_plan --> job_build_windows
    job_source_checks --> job_build_windows
    job_plan --> job_ci_status
    job_source_checks --> job_ci_status
    job_build_windows --> job_ci_status
    job_build_linux --> job_ci_status
    job_images --> job_ci_status
    job_products --> job_ci_status
    job_smokes --> job_ci_status
    job_tooling_only --> job_ci_status
    job_companion_checks --> job_ci_status
    job_readytorun --> job_ci_status
    job_engine_coverage --> job_ci_status
    job_engine_coverage_report --> job_ci_status
    job_engine_mutation --> job_ci_status
    job_engine_mutation_report --> job_ci_status
    job_plan --> job_companion_checks
    job_source_checks --> job_companion_checks
    job_build_windows --> job_companion_checks
    job_plan --> job_engine_coverage
    job_source_checks --> job_engine_coverage
    job_build_windows --> job_engine_coverage
    job_build_linux --> job_engine_coverage
    job_plan --> job_engine_coverage_report
    job_engine_coverage --> job_engine_coverage_report
    job_plan --> job_engine_mutation
    job_source_checks --> job_engine_mutation
    job_build_windows --> job_engine_mutation
    job_engine_coverage_report --> job_engine_mutation
    job_plan --> job_engine_mutation_report
    job_engine_mutation --> job_engine_mutation_report
    job_plan --> job_image_caches
    job_images --> job_image_caches
    job_plan --> job_images
    job_source_checks --> job_images
    event --> job_plan
    job_plan --> job_products
    job_source_checks --> job_products
    job_images --> job_products
    job_build_windows --> job_products
    job_plan --> job_readytorun
    job_source_checks --> job_readytorun
    job_images --> job_readytorun
    job_build_windows --> job_readytorun
    job_plan --> job_smokes
    job_source_checks --> job_smokes
    job_build_windows --> job_smokes
    event --> job_source_checks
    job_plan --> job_tooling_only
    job_source_checks --> job_tooling_only
    job_build_windows --> job_tooling_only
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| build-linux | reuses ./.github/workflows/shared-build.yml | plan, source-checks | <code>needs.plan.outputs.run&#95;engine&#95;coverage == 'true'</code> |  |
| build-windows | reuses ./.github/workflows/shared-build.yml | plan, source-checks | <code>needs.plan.outputs.run&#95;shared&#95;build == 'true'</code> |  |
| ci-status | runner ubuntu-26.04 | plan, source-checks, build-windows, build-linux, images, products, smokes, tooling-only, companion-checks, readytorun, engine-coverage, engine-coverage-report, engine-mutation, engine-mutation-report | <code>&#36;{{ always() &#38;&#38; !(github.event.action == 'edited' &#38;&#38; github.event.changes.body == null &#38;&#38; github.event.changes.base == null) &#38;&#38; !github.event.pull&#95;request.draft }}</code> | [`./scripts/Assert-CiPlanResults.ps1`](../../scripts/Assert-CiPlanResults.md) |
| companion-checks | reuses ./.github/workflows/workspace-component-ci.yml | plan, source-checks, build-windows | <code>&#36;{{ !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.source-checks.result == 'success' &#38;&#38; needs.plan.outputs.run&#95;companion&#95;checks == 'true' &#38;&#38; needs.build-windows.outputs.artifact != '' }}</code> |  |
| engine-coverage | <code>runner &#36;{{ matrix.runner }}</code> | plan, source-checks, build-windows, build-linux | <code>&#36;{{ !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.source-checks.result == 'success' &#38;&#38; needs.plan.outputs.run&#95;engine&#95;coverage == 'true' &#38;&#38; needs.build-windows.outputs.artifact != '' &#38;&#38; needs.build-linux.outputs.artifact != '' }}</code> | [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/Measure-EngineQualification.ps1`](../../scripts/Measure-EngineQualification.md) |
| engine-coverage-report | runner ubuntu-26.04 | plan, engine-coverage | <code>&#36;{{ !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.engine-coverage.result != 'skipped' }}</code> | [`./scripts/Measure-EngineQualification.ps1`](../../scripts/Measure-EngineQualification.md) |
| engine-mutation | runner windows-2025 | plan, source-checks, build-windows, engine-coverage-report | <code>&#36;{{ !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.source-checks.result == 'success' &#38;&#38; needs.plan.outputs.run&#95;engine&#95;mutation == 'true' &#38;&#38; needs.build-windows.outputs.artifact != '' &#38;&#38; (needs.plan.outputs.run&#95;engine&#95;coverage == 'false' &#124;&#124; needs.engine-coverage-report.result == 'success') }}</code> | [`./scripts/Select-MutationSeed.ps1`](../../scripts/Select-MutationSeed.md), [`./scripts/Measure-EngineQualification.ps1`](../../scripts/Measure-EngineQualification.md), [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md) |
| engine-mutation-report | runner ubuntu-26.04 | plan, engine-mutation | <code>&#36;{{ !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.engine-mutation.result != 'skipped' }}</code> | [`./scripts/Measure-EngineQualification.ps1`](../../scripts/Measure-EngineQualification.md) |
| image-caches | runner ubuntu-26.04 | plan, images | <code>&#36;{{ !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.images.result != 'skipped' &#38;&#38; github.event&#95;name == 'pull&#95;request' &#38;&#38; github.event.pull&#95;request.head.repo.full&#95;name == github.repository }}</code> | [`./scripts/Remove-PullRequestCaches.ps1`](../../scripts/Remove-PullRequestCaches.md) |
| images | reuses ./.github/workflows/linux-images.yml | plan, source-checks | <code>needs.plan.outputs.run&#95;products == 'true' &#124;&#124; needs.plan.outputs.run&#95;readytorun == 'true' &#124;&#124; needs.plan.outputs.renew&#95;image&#95;caches == 'true'</code> |  |
| plan | runner ubuntu-26.04 |  | <code>&#36;{{ !(github.event.action == 'edited' &#38;&#38; github.event.changes.body == null &#38;&#38; github.event.changes.base == null) &#38;&#38; !github.event.pull&#95;request.draft }}</code> | [`./scripts/Invoke-GitHubCiPlan.ps1`](../../scripts/Invoke-GitHubCiPlan.md), [`./scripts/Select-GitHubCiMatrix.ps1`](../../scripts/Select-GitHubCiMatrix.md) |
| products | reuses ./.github/workflows/ci.yml | plan, source-checks, images, build-windows | <code>&#36;{{ always() &#38;&#38; !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.source-checks.result == 'success' &#38;&#38; needs.images.result == 'success' &#38;&#38; needs.plan.outputs.run&#95;products == 'true' &#38;&#38; needs.build-windows.outputs.artifact != '' }}</code> |  |
| readytorun | reuses ./.github/workflows/quietly-readytorun.yml | plan, source-checks, images, build-windows | <code>&#36;{{ !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.source-checks.result == 'success' &#38;&#38; needs.images.result == 'success' &#38;&#38; needs.plan.outputs.run&#95;readytorun == 'true' &#38;&#38; needs.build-windows.outputs.artifact != '' }}</code> |  |
| smokes | reuses ./.github/workflows/workspace-component-ci.yml | plan, source-checks, build-windows | <code>&#36;{{ !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.source-checks.result == 'success' &#38;&#38; needs.plan.outputs.run&#95;smokes == 'true' &#38;&#38; needs.build-windows.outputs.artifact != '' }}</code> |  |
| source-checks | runner ubuntu-26.04 |  | <code>&#36;{{ !(github.event.action == 'edited' &#38;&#38; github.event.changes.body == null &#38;&#38; github.event.changes.base == null) &#38;&#38; !github.event.pull&#95;request.draft }}</code> | [`./scripts/Invoke-WorkspaceChecks.ps1`](../../scripts/Invoke-WorkspaceChecks.md) |
| tooling-only | reuses ./.github/workflows/tooling-ci.yml | plan, source-checks, build-windows | <code>&#36;{{ always() &#38;&#38; !cancelled() &#38;&#38; needs.plan.result == 'success' &#38;&#38; needs.source-checks.result == 'success' &#38;&#38; needs.plan.outputs.run&#95;tooling == 'true' &#38;&#38; (needs.plan.outputs.tooling&#95;requires&#95;build == 'false' &#124;&#124; needs.build-windows.outputs.artifact != '') }}</code> |  |

<!-- workflow-generated:end -->

See [companion layout and selective CI](../../README-companion-layout-and-ci.md).

## Pull request checklist

The script test worker checkboxes pass their counts as `script_test_workers` to `tooling-ci.yml`, and make the plan select every script test.

A pull request passes `reuse_results: true` to `products` and `tooling-only`; a push to develop and a manual run pass `false` and run every selected job. See [result reuse](script-ci.md#result-reuse).

The script mutation cache checkbox passes `script_mutation_no_input_cache` to `tooling-ci.yml`. It changes how the selected script mutation shards run. Their selection still comes from the diff and the repository script mutation checkbox.

PR description edits recompute the plan. Invoke-GitHubCiPlan passes the raw description to New-CiImpactPlan, and the required check verifies complete evidence from the selected jobs and the current PR. See [PR options](../../README-pull-request-ci.md).

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
