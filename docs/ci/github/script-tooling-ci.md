# tooling-ci.yml

<!-- workflow-source-sha256: 4D7E0F0ED81C28AF407EA9E99230112C3DFAE3423892BDB33964CAF0BA123EB1 -->

## Purpose

Reusable repository-automation qualification, run once independently of the product matrix. The Pester tests of `test/scripts` qualify `scripts/`, including packaging and distribution entry points that need the built checkout. The script tests run on Windows, Ubuntu and Alpine; the script mutation runs [PSMutant](https://github.com/Fortigi/PSMutant) over the `scripts/lib` modules in balanced batches and requires 100 % with no survivor on each. Measurements and product profiling occur on separate runners.

Core built without the Git companion is product qualification: [ci.yml](script-ci.md#core-without-the-git-companion) runs it for every suite that declares Core evidence.

The run-profile tooling is a set of `scripts/` modules, qualified by the script tests and the script mutation. No job here compiles product code: the caller passes the ID of its shared build as `build_artifact`, and a selection that needs the engine fails without it (`SharedBuildArtifactRequired`).

## Scope and selection

Optional `workflow_call` inputs choose what runs and how the mutation jobs execute. Callers that pass no inputs, such as `ci.yml`, keep the full incremental campaign.

| Input | Default | Values |
| --- | --- | --- |
| `scope` | `full` | `full` runs every job. `scripts` runs only the script tests and the script mutation. |
| `script_tests` | `all` | `all`, or a JSON array of test files relative to `test/scripts`. |
| `script_test_workers` | `[]` | JSON array of distinct worker counts, from 1 to 64. The script tests run once with each; an empty array selects the processors of the runner minus one, at least one. |
| `script_mutation_targets` | `all` | `all`, or a JSON array of module names from `test/scripts/psmutant.config.json`. |
| `script_mutation_no_input_cache` | `false` | `true` skips the seed download and runs every selected mutant again (`-RefreshCache`). The batch still uploads its new report. |
| `mutation_parallel` | `true` | `false` runs one batch at a time, each with one PSMutant worker. |
| `reuse_results` | `false` | `true`, on pull requests only, reuses a green script test or script mutation result of an earlier run of the same job context that no change since then reaches. |

With `reuse_results`, each script test row runs the `result-cache-use` action before the NuGet
cache ([Invoke-CiResultCache](../../scripts/Invoke-CiResultCache.md)):

- A script test file of a selection is reused unless the change selects that file or the full tooling. The files left
  run as an explicit list, a partial run without coverage, and a row with none left skips its run.
- A full run can reuse its coverage and every file together. Automatic worker rows can also reuse intact
  groups after script or test edits. Any group that hit a changed library runs again. The host or Alpine guest checks the combined coverage against the live
  command inventory. Explicit worker experiments keep their original grouping.
- The Alpine row restores the pinned YAML parser first, since the decision reads the companion catalogue on the host,
  and its context names the SDK image.
- Each row records what ran green with `result-cache-save` after every completed run, from `report.json` of the host
  or the guest, so a failed file runs again next time while the green ones are kept. It records the coverage only
  for a run of every file that succeeded and met its target, so a coverage failure never turns green on a later run.
- A reuse uploads its receipt as `serard-lab-quietly-result-reuse-tooling-…`.

With `reuse_results` the automatic native test rows check the preceding successful matrix by runner image,
batch membership, worker mode, source impact and result digest. Each host contributes only its pending rows
to the matrix and uploads the restored reports and receipts. The completeness job still checks every selected
module on both platforms even if no batch needs a runner. A missing plan uses the original selection.
`script_mutation_no_input_cache` disables both levels of reuse. Each scheduled batch retains its own cache check.

- The batch is reused only as a whole: no change since its last green run may reach one of its modules, and the
  modules of the batch must be the same.
- A reused batch prepares no tool, downloads no seed and runs no mutant. It uploads the report of that run under the
  artifact name of this one, which `script-mutation-complete` reads, and its receipt as
  `serard-lab-quietly-result-reuse-tooling-script-mutation-<batch>-…`.
- A batch that ran and passed records its run directory with `result-cache-save`. A failed batch records nothing.

`companions-ci.yml` passes `scope: scripts` when only `scripts/` or `test/scripts/` changed. It then passes the files and modules those changes reach, as computed by [ScriptsImpact](../../scripts/lib/ScriptsImpact.md). A manual `Tooling` dispatch of `companions-ci.yml` runs every script test and mutation target again.

The `script-selection` job always runs. It validates the inputs with `Resolve-QuietScriptsCiSelection` and expands `all` to every test file and every module. Its outputs are:

- `tests`;
- `run_tests`;
- `workers`, a JSON array of worker counts, `[0]` by default;
- `requires_build`;
- `targets`, a JSON array of module names;
- `windows_targets`, a JSON array of those that are mutated on Windows as well;
- `batches`, a JSON array of `{name, os, targets}`, one entry per mutation job;
- `run_mutation`.

An invalid scope, an unknown name, an invalid worker count, or a `full` scope with a partial selection fails this job, and therefore the workflow.

## Script tests and script mutation

Two jobs run the script tests when `run_tests` is true, each with its own bound:

- `script-tests` runs [Invoke-ScriptsTests](../../scripts/Invoke-ScriptsTests.md) on the runner itself, on `windows-2025` and `ubuntu-26.04`, within 120 minutes.
- `script-tests-alpine` runs the same selection on Alpine musl x64, on `ubuntu-26.04` through [Invoke-ContainerScriptsTests](../../scripts/Invoke-ContainerScriptsTests.md) `-ContainerRuntime docker -Pull`, within 150 minutes. The guest is the official .NET SDK Alpine image of `SCRIPTS_TESTS_IMAGE`: its tag follows `global.json` and its index digest pins it, and `ContainerScriptsTests.Tests.ps1` fails when the tag and `global.json` part ways. The host only restores and verifies the pinned tool archives; the guest installs them offline and restores the workspace. When the selection needs the engine, the host verifies the shared build with `load-ci-build`, and the guest receives its archive (`-BuildArtifactDirectory ./artifacts/ci-build`), installs it and verifies it with `Build-Workspace.ps1 -Suite Git -RequireVerifiedBuild`: its six engine publications include `linux-musl-x64`. A selection that needs no build skips it (`-SkipBuild`). Its report lands under `artifacts/script-tests/guest`.

Both are matrices with one row per worker count (`fromJson` of the `script-selection` workers, `fail-fast: false`), passed as `-ThrottleLimit`. The default, 0, becomes every processor of the runner but one, at least one; names and artifacts show it as `auto`. Outside GitHub, on a workstation or in a container on it, `Invoke-ScriptsTests.ps1` leaves two processors free. The [script test checkboxes](../../README-pull-request-ci.md#script-test-workers) of a pull request request other counts. The deadlines leave room for one worker, which runs every file in a row.

How each job runs depends on the selection:

- With `all`, it runs every test with `-Headless -Coverage`. This is the only qualifying run with coverage.
- Otherwise it runs `-Headless -Path <selected files>`. That is a partial run, without coverage, because coverage is global.

Its tools come from [Initialize-TestTools](../../scripts/Initialize-TestTools.md), after the `cache-test-tools` action has restored the pinned archives. The archives are keyed by OS and the hash of `scripts/lib/RunToolCache.psm1`, and each SHA-256 is re-verified before extraction.

Some test files drive git through `quiet` and declare `#ScriptsImpact: RequiresBuild`, such as the [Start-QuietWorkBranch](../../scripts/Start-QuietWorkBranch.md) integration tests. When one is selected, a `script-tests` row restores the workspace and installs the shared build of the caller.

Each `script-tests` row uploads its report, JUnit, coverage and log as `serard-lab-quietly-script-tests-<os>-workers<count>-<sha>-attempt<n>`, and `script-tests-alpine` as `serard-lab-quietly-script-tests-alpine-workers<count>-<sha>-attempt<n>`, with the guest's files under `guest/`.

The `script-mutation` matrix has one job per batch of selected modules (`fromJson` of the `script-selection` batches), with `fail-fast: false`, on the runner image of the batch, within 150 minutes. It runs when `run_mutation` is true and the script tests allow it:

- It waits for every `script-tests` and `script-tests-alpine` row. Mutants measure the tests, so they say nothing while a test fails.
- When a row fails, no batch starts. `script-mutation-complete` then fails with `ScriptMutationShardJobsRequired`: a campaign that did not run is never a success. A defect that only the mutation shows appears in the next run.
- When the selection holds modules but no test, both test jobs are skipped and the batches start.

`Get-QuietScriptMutationBatches` of [ScriptsImpact](../../scripts/lib/ScriptsImpact.md) deals the configuration into sixteen batches on `ubuntu-26.04`, `batch-01` to `batch-16`:

- Batches are balanced by duration. A module that lasts about two minutes or more without a previous report declares its `_minutes` in the configuration, as measured on GitHub; the others count for one minute.
- The longest module is dealt first. Each module goes to the batch with the fewest minutes so far.
- The batch of a module depends on the configuration alone, never on the selection. A run with a partial selection starts only the batches that hold a selected module.
- Appending a module at the end of `mutate` without `_minutes` moves no other module. Changing a `_minutes`, or inserting or removing a module, can move others to another batch, whose seed has no report for them. Update `_minutes` when one batch clearly outlasts the others, not at each run.

PSMutant makes no mutant on a line that the tests do not run, and the tests on Linux never run a Windows-only line. The modules that `_windows` of the configuration lists are therefore mutated once more on `windows-2025`, whole, in two batches dealt by the same rules: `windows-01` and `windows-02`. Today they are `Common`, `EditorExtensions`, `Fix-WindowsDefender` and `Unblock-PowerShellHost`. The Windows-only lines of the other modules still have no mutation verdict.

Each job prepares the pinned Pester and PSMutant with [Initialize-TestTools](../../scripts/Initialize-TestTools.md) `-Tool pester,psmutant`. It then restores the pinned YAML parser into the checkout with [Restore-CoreResources](../../scripts/Restore-CoreResources.md) `-IncludePackage yamldotnet`, from the resource archives that the `bootstrap` action restored. The tests of the workflow-map modules read it from the checkout, outside PSMutant's sandbox, so those modules declare it, with the resource lock, in `_inputs`.

The job then runs one [Invoke-ScriptsMutation](../../scripts/Invoke-ScriptsMutation.md) campaign for the whole batch: `-Headless -Offline -Target <modules> -Workers <n> -TimeoutSeconds 8400 -RunDirectory artifacts/script-mutation/<batch> -CacheDirectory .cache/script-mutation`, plus `-RefreshCache` when `script_mutation_no_input_cache` is set. `-Workers` is 0 by default: the processors of the runner less one, at most four. One PSMutant run dispatches every mutant from a single scheduler and stops scaling at about four workers, so the batches, up to eighteen at once, supply the parallelism. With `mutation_parallel` false, it is 1 and the batches run one at a time. A failed campaign fails the step with `ScriptMutationBatchFailed: <batch>`, after the driver has printed the score of each module, each survivor and each failed gate condition.

The render step runs after the campaign, including after a failed step. [Export-CampaignReport](../../scripts/Export-CampaignReport.md) `-Kind ScriptMutation` reads the batch's `result.json` and writes `report.md` and `report.html`: a chart of killed, timed-out and surviving mutants per module, the score table and the survivors. It adds them to the job summary with the outcome of the step. The job uploads one artifact named for the SHA, batch and attempt: `result.json`, PSMutant's `report.json`, `report.md`, `report.html`, the run's `psmutant.config.json`, `mutants.jsonl` and the worker logs. `mutants.jsonl` holds the verdict of each mutant as PSMutant judged it, so a batch stopped before PSMutant wrote its report, by the job's `timeout-minutes` included, still shows which mutants were killed and which survived. That journal is evidence, not a seed: only a complete report is kept for the next run.

Each batch carries the previous PSMutant report of its selection in `.cache/script-mutation`, as an artifact named `serard-lab-quietly-script-mutation-seed-<os>-<batch>`: the seed. It used to be a GitHub Actions cache, but the image caches fill the 10 GiB of the repository and GitHub evicted the report before the next run, which then printed `cache=empty`. Artifacts have their own storage.

- [Select-MutationSeed](../../scripts/Select-MutationSeed.md) picks the newest unexpired seed of the batch, unless `script_mutation_no_input_cache` is set. It trusts the run's own branch and head repository first, then the base and default branches of this repository: the scopes in which the run could read a cache. A fork's branch named like `develop` is refused.
- `actions/download-artifact` extracts that seed into `.cache/script-mutation`. The selection and the download run with `continue-on-error`: without a seed the campaign reruns every mutant.
- PSMutant reuses the verdicts of a module whose key, its content, its tests and the scripts they run, did not change. The driver drops the cached report when a file that `_inputs` names changed.
- A partial selection is its own slot of the directory, keyed by the selected paths, so it never replaces the report of the whole batch.
- `actions/upload-artifact` uploads the directory under the same name after the campaign, even after a failure, with hidden files, `overwrite` for a rerun and 30 days of retention. The driver writes only a complete report into it, never a partial one or a crash; an empty directory uploads nothing.
- The job asks for `actions: read` to list the artifacts, so each workflow that calls `tooling-ci.yml` grants it to the calling job.
- [pr-cache-cleanup.yml](script-pr-cache-cleanup.md) deletes the seeds of a pull request's runs once it closes.

`script-mutation-complete` runs unless the workflow is cancelled or the selection succeeded with no module. A failed selection therefore still fails it.

1. It first requires the matrix itself to succeed (`ScriptMutationShardJobsRequired`).
2. It then downloads only this SHA and attempt's batch artifacts, those of the Windows batches into a directory of their own when the selection has any.
3. Finally, [Assert-ScriptMutationShards](../../scripts/Assert-ScriptMutationShards.md) `-Target <selected>` requires exactly the selected modules, each in a batch that passed. It runs once for the Linux batches (`receipt.json`) and once for the Windows ones (`windows-receipt.json`), and the job uploads the receipts.

In the `scripts` scope, the result aggregates of the skipped full-only jobs read `skipped`. The caller relies on the reusable workflow's own result, which fails when any job fails.

## Validation and limits

An always-running result job observes the four jobs:
script-tests, script-tests-alpine, script-mutation and script-mutation-complete. It exports
functional_result, mutation_result and completion_result through workflow_call.
Each result is the worst of its members:

- functional covers both script test jobs;
- mutation covers the script mutation matrix;
- completion covers its completion job.

Mutation execution and exact module verification remain distinct.
The job writes only closed result strings through Write-ToolingResults.ps1.
Unknown or absent prerequisite fields become failure. A missing result job/output
also blocks the caller, which separately requires overall workflow success.
Cancellation may prevent hosted output delivery; missing evidence never qualifies.

Failures in any job fail this reusable workflow and its calling gate. Artifact uploads require started campaigns, so a skipped step cannot create an empty-artifact failure. Local partial tests do not establish the complete hosted campaign or a measured speedup. This workflow never publishes packages.

Native orchestration and test/smoke steps select checksum-pinned GA PowerShell through the local setup-powershell action. The jobs that also need the container runtime preset and the resource archives use the `bootstrap` action, which runs the three in that order. Linux guest images retain their own reviewed lock (7.7.1; Alpine ARM64 built from source). The setup changes only the job PATH; it does not install a machine-wide host or enable optional Preview.

## Triggers

Reusable workflow_call from CI or the tooling-only entry point; no independent publication trigger.

## Scripts and effects

Script tests with coverage run one worker per group of files and merge the commands the groups executed: see [Invoke-ScriptsTests](../../scripts/Invoke-ScriptsTests.md). An automatic pull request row that receives a coverage plan deals at least eight groups, whatever its workers; a row with a checked worker count deals one group per worker. The mutation_parallel input limits the batches and the PSMutant workers of each. Full tooling still requires the script mutation evidence of every module.

Uses the shared scripts/ entry points, discovered manifests, selected source-bound builds and private artifacts described above. Git identifies committed internal sources; generated execution receipts retain actual source hashes and dirty state. Pinned external resources retain their dedicated locks. Network access is limited to pinned dependency preparation, verified image caches and explicit GitHub evidence reads. No module publication occurs here.

The `results`, `script-tests-alpine` and `script-mutation-complete` jobs prepare the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require.

## Mutation completion and artifact flow

```mermaid
flowchart TD
    T[Script tests on Windows, Ubuntu and Alpine] --> M[Script mutation: one PSMutant run per batch]
    M --> R[result.json per SHA, batch and attempt]
    R --> V[Every selected module once per host, each batch passing]
    V --> C[Completion receipt]
    C --> OK[Reusable workflow success requires all jobs]
```

The completion job downloads only the current SHA/attempt and requires every selected module. See [script responsibilities and dates](../README.md).
<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/tooling-ci.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: workflow_call"]
    job_results["results"]
    job_script_mutation["script-mutation"]
    job_script_mutation_complete["script-mutation-complete"]
    job_script_selection["script-selection"]
    job_script_tests["script-tests"]
    job_script_tests_alpine["script-tests-alpine"]
    job_script_tests --> job_results
    job_script_tests_alpine --> job_results
    job_script_mutation --> job_results
    job_script_mutation_complete --> job_results
    job_script_selection --> job_script_mutation
    job_script_tests --> job_script_mutation
    job_script_tests_alpine --> job_script_mutation
    job_script_selection --> job_script_mutation_complete
    job_script_tests --> job_script_mutation_complete
    job_script_tests_alpine --> job_script_mutation_complete
    job_script_mutation --> job_script_mutation_complete
    event --> job_script_selection
    job_script_selection --> job_script_tests
    job_script_selection --> job_script_tests_alpine
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| results | runner ubuntu-26.04 | script-tests, script-tests-alpine, script-mutation, script-mutation-complete | <code>&#36;{{ always() }}</code> | [`./scripts/Write-ToolingResults.ps1`](../../scripts/Write-ToolingResults.md) |
| script-mutation | <code>runner &#36;{{ matrix.batch.os }}</code> | script-selection, script-tests, script-tests-alpine | <code>&#36;{{ !cancelled() &#38;&#38; needs.script-selection.outputs.run&#95;mutation == 'true' &#38;&#38; contains(fromJson('&#91;"success","skipped"&#93;'), needs.script-tests.result) &#38;&#38; contains(fromJson('&#91;"success","skipped"&#93;'), needs.script-tests-alpine.result) &#38;&#38; !(needs.script-tests.outputs.planned&#95;Linux == 'true' &#38;&#38; needs.script-tests.outputs.planned&#95;Windows == 'true' &#38;&#38; !needs.script-tests.outputs.pending&#95;Linux &#38;&#38; !needs.script-tests.outputs.pending&#95;Windows) }}</code> | [`./scripts/Initialize-TestTools.ps1`](../../scripts/Initialize-TestTools.md), [`./scripts/Restore-CoreResources.ps1`](../../scripts/Restore-CoreResources.md), [`./scripts/Select-MutationSeed.ps1`](../../scripts/Select-MutationSeed.md), [`./scripts/Invoke-ScriptsMutation.ps1`](../../scripts/Invoke-ScriptsMutation.md), [`./scripts/Export-CampaignReport.ps1`](../../scripts/Export-CampaignReport.md) |
| script-mutation-complete | runner ubuntu-26.04 | script-selection, script-tests, script-tests-alpine, script-mutation | <code>&#36;{{ always() &#38;&#38; !cancelled() &#38;&#38; needs.script-selection.outputs.run&#95;mutation != 'false' }}</code> | [`./scripts/Assert-ScriptMutationShards.ps1`](../../scripts/Assert-ScriptMutationShards.md) |
| script-selection | runner ubuntu-26.04 |  | default success condition | [`./scripts/lib/ScriptsImpact.psm1`](../../scripts/lib/ScriptsImpact.md) |
| script-tests | <code>runner &#36;{{ matrix.os }}</code> | script-selection | <code>needs.script-selection.outputs.run&#95;tests == 'true'</code> | [`./scripts/Initialize-TestTools.ps1`](../../scripts/Initialize-TestTools.md), [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/Invoke-ScriptsTests.ps1`](../../scripts/Invoke-ScriptsTests.md), [`./scripts/Select-MutationSeed.ps1`](../../scripts/Select-MutationSeed.md), [`./scripts/Invoke-CiResultCache.ps1`](../../scripts/Invoke-CiResultCache.md) |
| script-tests-alpine | runner ubuntu-26.04 | script-selection | <code>needs.script-selection.outputs.run&#95;tests == 'true'</code> | [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/Restore-CoreResources.ps1`](../../scripts/Restore-CoreResources.md), [`./scripts/Initialize-TestTools.ps1`](../../scripts/Initialize-TestTools.md), [`./scripts/Invoke-ContainerScriptsTests.ps1`](../../scripts/Invoke-ContainerScriptsTests.md) |

<!-- workflow-generated:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
