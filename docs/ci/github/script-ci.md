# ci.yml

<!-- workflow-source-sha256: 7F191EBA9AA2C8E4D0AC7CBAA371975E31FB13722308CD9B26FA92E1C7F2A594 -->

## Purpose

Shared product qualification engine. The same workflow accepts the generated companion profiles; the affected CSharp project paths of the PR matrix only distinguish reusable results. Full mode retains locked native Windows/Linux qualification, explicit optional Preview, Core performance evidence, source-bound distributions and the exact-revision gate. Smoke/build modes route to workspace-component-ci.yml. Profile validation runs before expensive work. Artifacts are suite-scoped to avoid matrix collisions; All retains the legacy serard-lab-quietly-qualification-gate artifact name consumed by publication.

## Triggers

Reusable workflow_call and explicit workflow_dispatch.

## Scripts and effects

No job here compiles product code. A caller passes the ID of its shared build as `build_artifact`; without one, as in a manual run, the `build` job calls [shared-build.yml](script-shared-build.md) once. Every consumer needs that job and accepts it skipped only when the caller passed a build. The Windows and Linux rows download the immutable artifact and restore the selected NuGet closure. The rows verify the required ReadyToRun RID using `-RequireVerifiedBuild` and execute the existing host matrix with `-SkipBuild`. NuGet packages are cached per runner OS and architecture under `serard-lab-quietly-nuget-…`: the Windows job through the `cache-nuget` action, the Linux result job through an explicit restore and save of the same key.

The `validate` job stops after 10 minutes. A caller whose own plan job already ran the same validation passes `prevalidated: true`, and the job is skipped:
- `companions-ci.yml` does, for every product row: its planner runs `Invoke-ComponentCheck.ps1 -ValidateOnly` with the arguments of the row before it writes any output ([New-CiImpactPlan](../../scripts/New-CiImpactPlan.md#validated-calls));
- any other caller, and a manual dispatch, leave the default `false` and are validated here;
- `component-check` and `linux-matrix` accept a passed validation, or a skipped one when `prevalidated` is set, and nothing else. Every job after them names the results it accepts too, since a skipped job otherwise skips each job that needs it, directly or not;
- `component-check` hands the same value on to `workspace-component-ci.yml`.

The Windows and Linux verification steps read their RID from the `MATRIX_RID` job variable; no matrix expression is pasted into a script. The Windows job prepares its own PowerShell host, stable or preview, and asks `cache-resources` for the archive of that channel. It does so right after checkout and that cache, before any repository script, even on a row that reuses its results. It then runs [Enable-WindowsSymbolicLinks](../../scripts/Enable-WindowsSymbolicLinks.md), so that a test may create a link. Every other job gets the stable host archive from `setup-powershell`, which runs the same script on Windows.

Profile validation initializes the checkout's deterministic GitHub environment immediately after checkout, like execution jobs. It performs no product build. The Linux matrix job restores the pinned resource archive cache before `Initialize-CiCompanions.ps1` reads the YAML catalogue. It then writes the four native targets with `Select-GitHubCiMatrix.ps1 -TargetsOnly`; the image producer receives them as `matrix_json` and the test driver fans out over the same output. The `validate`, Linux matrix and Linux driver jobs start with the `bootstrap` action: stable host, container runtime, resource archives. The consumer extracts and verifies YamlDotNet in the current checkout.

Uses profile validation, source-bound build preparation, explicit selected qualification/smoke entry points and private artifacts. The PR planner publishes plan.json and impact.md. GitHub may prepare pinned SDK/PowerShell resources and verified image caches. No module publication or repository setting change is performed here.

The `qualification-gate` and `performance-results` jobs prepare the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require. The `windows` job prepares its own host and the `linux-matrix` job uses the `bootstrap` action, both before any repository script.

## Core without the Git companion

The `core-independence` job proves that Core builds and passes its whole suite without the Git companion. It runs
[Test-CoreIndependence](../../scripts/Test-CoreIndependence.md) on `windows-2025`, after `linux-matrix`, for a full
qualification of a suite that declares Core evidence (`has_core`), and is skipped otherwise. The script copies the
sources without the real Git module into a short temporary path, which avoids Windows native-library path limits,
installs only Core and Core.Tests, and runs the complete Core suite; Git remains an executable fixture dependency. Saved
evidence records the isolated source and binary identity and the generated scripted companion regression.

The job compiles nothing: `load-ci-build` verifies the shared build against the checkout
revision, and the script, given `-BuildArtifactDirectory ./artifacts/ci-build`, installs Core's distributions in the
Git-free copy and verifies them there with `Build-Workspace.ps1 -Suite Core -RequireVerifiedBuild`. That check hashes
the copy's own Core closure and restores its packages, so a Core input or reference that needs Git fails the job
instead of being compiled. `independence.json` then records `ReusedBuild: true`.

Its artifact, `serard-lab-quietly-core-independence-<suite>`, keeps the top-level JSON reports, receipts and
diagnostic logs and the isolated case-worker reports for fourteen days. It excludes nested fixture workspaces,
binaries and generated packages, and missing report evidence fails the upload. The gate passes its result as
`-IndependenceResult`: success is required when the suite declares Core evidence, skipped otherwise.

## Result reuse

With `reuse_results` (default `false`; `companions-ci.yml` sets it on pull requests only), each Windows and Linux row
first runs the `result-cache-use` action, before the NuGet cache. It restores the newest result entry of its exact
context (`serard-lab-quietly-results-v1-product-<digest>-`, the digest naming the job, suite, build projects,
performance flag, matrix row and runner image) and reuses its green result when the change since that result selects
nothing of the suite ([Invoke-CiResultCache](../../scripts/Invoke-CiResultCache.md)). A reused row skips the NuGet
cache, the build, the image load, the suites and the evidence assembly. It uploads the cached evidence as
`serard-lab-quietly-reused-evidence-…` and its reuse receipt as `serard-lab-quietly-result-reuse-<suite>-…`. A row
that ran and succeeded records its result with `result-cache-save`, under a key of its run attempt.

A row that collects Core performance reuses its result like any other; a reused Windows row prepares no profiler.
`performance-results` then downloads the reused evidence beside the evidence of the rows that ran, and the reuse
receipts, which it passes to [New-CorePerformanceReport](../../scripts/New-CorePerformanceReport.md) as
`-ReuseDirectory`. The report accepts a bundle of another revision only at the revision that a product receipt of the
suite names, and states that those measurements were not taken on this revision. The performance flag is part of
the context, so a profiled row never reuses the result of an unprofiled one.

With `reuse_results`, `core-independence` also runs `result-cache-use` before the NuGet cache, under the context
`{"job":"core-independence"}`. Its green result is reused unless the change selects Core or the full tooling; its
receipt is `serard-lab-quietly-result-reuse-<suite>-core-independence-…`, and it records a fresh success with
`result-cache-save`.

The gate downloads the reuse receipts of its suite when `reuse_results` is set and passes them as `-ReuseDirectory`.
The receipt lists them as `ReusedResults`, and the gate then withholds `qualified_sha`: publication and develop
evidence reject such a receipt.

The `tooling` job grants `contents: read` and `actions: read` to [tooling-ci.yml](script-tooling-ci.md): its script mutation batches list the seed artifacts of earlier runs. GitHub refuses a whole run at startup when a called job asks for more than its caller grants, even a job that would be skipped.

## Validation and limits

The stable automatic gate requires planning, source checks, generated-layout tests and every selected job. Skipped scopes are untested, not passed. A smoke/build result is not full product or publication qualification. Full native product runs retain their declared host/RID matrix, profiling policy and explicit TTY/Preview exclusions. Cache hits require source/payload/target verification; partial restores rebuild stale distributions.

The Linux test driver starts after the image producer succeeds. Standalone calls invoke the reusable `linux-images.yml`. Companion calls set `images_prepared` after their shared producer succeeds and use its workspace handoff. Each consumer checks the run, revision, RID, archive hash or GHCR digest, and image labels before executing the suites. A develop cache-only dispatch runs preparation without exporting archives or qualifying a revision.

Only a hosted run proves that a skipped `validate` job leaves the matrix, Windows and Linux jobs running. Local WorkspaceLayout and CompanionSmoke reports exercise the selection and actual integration paths. Hosted matrix results must be inspected for the delivered revision. Authored workflow-source-sha256 receipts are reviewed separately from generated YAML and job graphs.

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/ci.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: workflow_call, workflow_dispatch"]
    job_build["build"]
    job_component_check["component-check"]
    job_core_independence["core-independence"]
    job_linux_images["linux-images"]
    job_linux_matrix["linux-matrix"]
    job_linux_result["linux-result"]
    job_performance_results["performance-results"]
    job_qualification_gate["qualification-gate"]
    job_tooling["tooling"]
    job_validate["validate"]
    job_windows["windows"]
    job_validate --> job_build
    job_validate --> job_component_check
    job_build --> job_component_check
    job_linux_matrix --> job_core_independence
    job_build --> job_core_independence
    job_linux_matrix --> job_linux_images
    job_validate --> job_linux_matrix
    job_linux_matrix --> job_linux_result
    job_linux_images --> job_linux_result
    job_build --> job_linux_result
    job_linux_matrix --> job_performance_results
    job_windows --> job_performance_results
    job_linux_result --> job_performance_results
    job_linux_matrix --> job_qualification_gate
    job_windows --> job_qualification_gate
    job_linux_result --> job_qualification_gate
    job_performance_results --> job_qualification_gate
    job_core_independence --> job_qualification_gate
    job_tooling --> job_qualification_gate
    job_build --> job_tooling
    event --> job_validate
    job_linux_matrix --> job_windows
    job_build --> job_windows
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| build | reuses ./.github/workflows/shared-build.yml | validate | <code>&#36;{{ !cancelled() &#38;&#38; (needs.validate.result == 'success' &#124;&#124; (inputs.prevalidated &#38;&#38; needs.validate.result == 'skipped')) &#38;&#38; inputs.build&#95;artifact == '' &#38;&#38; !inputs.images&#95;only }}</code> |  |
| component-check | reuses ./.github/workflows/workspace-component-ci.yml | validate, build | <code>&#36;{{ !cancelled() &#38;&#38; (needs.validate.result == 'success' &#124;&#124; (inputs.prevalidated &#38;&#38; needs.validate.result == 'skipped')) &#38;&#38; (needs.build.result == 'success' &#124;&#124; (inputs.build&#95;artifact != '' &#38;&#38; needs.build.result == 'skipped')) &#38;&#38; (inputs.qualification&#95;mode == 'smoke' &#124;&#124; inputs.qualification&#95;mode == 'build') }}</code> |  |
| core-independence | runner windows-2025 | linux-matrix, build | <code>&#36;{{ !cancelled() &#38;&#38; needs.linux-matrix.result == 'success' &#38;&#38; (needs.build.result == 'success' &#124;&#124; (inputs.build&#95;artifact != '' &#38;&#38; needs.build.result == 'skipped')) &#38;&#38; needs.linux-matrix.outputs.has&#95;core == 'true' &#38;&#38; !inputs.images&#95;only &#38;&#38; (inputs.qualification&#95;mode == '' &#124;&#124; inputs.qualification&#95;mode == 'full') }}</code> | [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/Test-CoreIndependence.ps1`](../../scripts/Test-CoreIndependence.md) |
| linux-images | reuses ./.github/workflows/linux-images.yml | linux-matrix | <code>&#36;{{ !cancelled() &#38;&#38; needs.linux-matrix.result == 'success' &#38;&#38; !inputs.images&#95;prepared &#38;&#38; (inputs.images&#95;only &#124;&#124; inputs.qualification&#95;mode == '' &#124;&#124; inputs.qualification&#95;mode == 'full') }}</code> |  |
| linux-matrix | runner ubuntu-26.04 | validate | <code>&#36;{{ !cancelled() &#38;&#38; (needs.validate.result == 'success' &#124;&#124; (inputs.prevalidated &#38;&#38; needs.validate.result == 'skipped')) &#38;&#38; (inputs.qualification&#95;mode == '' &#124;&#124; inputs.qualification&#95;mode == 'full') }}</code> | [`./scripts/Select-PowerShellCiMatrix.ps1`](../../scripts/Select-PowerShellCiMatrix.md), [`./scripts/lib/GitHubCi.psm1`](../../scripts/lib/GitHubCi.md), [`./scripts/Initialize-CiCompanions.ps1`](../../scripts/Initialize-CiCompanions.md), [`./scripts/Select-GitHubCiMatrix.ps1`](../../scripts/Select-GitHubCiMatrix.md) |
| linux-result | <code>runner &#36;{{ matrix.runner }}</code> | linux-matrix, linux-images, build | <code>&#36;{{ !cancelled() &#38;&#38; (needs.build.result == 'success' &#124;&#124; (inputs.build&#95;artifact != '' &#38;&#38; needs.build.result == 'skipped')) &#38;&#38; !inputs.images&#95;only &#38;&#38; (inputs.qualification&#95;mode == '' &#124;&#124; inputs.qualification&#95;mode == 'full') &#38;&#38; needs.linux-matrix.result == 'success' &#38;&#38; (needs.linux-images.result == 'success' &#124;&#124; (inputs.images&#95;prepared &#38;&#38; needs.linux-images.result == 'skipped')) }}</code> | [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/Build-Workspace.ps1`](../../scripts/Build-Workspace.md), [`./scripts/Initialize-Profilers.ps1`](../../scripts/Initialize-Profilers.md), [`./scripts/Invoke-GitHubCi.ps1`](../../scripts/Invoke-GitHubCi.md), [`./scripts/New-CoreEvidenceBundle.ps1`](../../scripts/New-CoreEvidenceBundle.md), [`./scripts/New-CorePerformanceReport.ps1`](../../scripts/New-CorePerformanceReport.md), [`./scripts/Export-CiFailureDiagnostics.ps1`](../../scripts/Export-CiFailureDiagnostics.md) |
| performance-results | runner ubuntu-26.04 | linux-matrix, windows, linux-result | <code>&#36;{{ always() &#38;&#38; !inputs.images&#95;only &#38;&#38; (inputs.qualification&#95;mode == '' &#124;&#124; inputs.qualification&#95;mode == 'full') &#38;&#38; inputs.collect&#95;performance &#38;&#38; needs.linux-matrix.outputs.has&#95;core == 'true' }}</code> | [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/New-CorePerformanceReport.ps1`](../../scripts/New-CorePerformanceReport.md) |
| qualification-gate | runner ubuntu-26.04 | linux-matrix, windows, linux-result, performance-results, core-independence, tooling | <code>&#36;{{ always() &#38;&#38; !inputs.images&#95;only &#38;&#38; (inputs.qualification&#95;mode == '' &#124;&#124; inputs.qualification&#95;mode == 'full') }}</code> | [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/Assert-QualificationGate.ps1`](../../scripts/Assert-QualificationGate.md) |
| tooling | reuses ./.github/workflows/tooling-ci.yml | build | <code>&#36;{{ !cancelled() &#38;&#38; (needs.build.result == 'success' &#124;&#124; (inputs.build&#95;artifact != '' &#38;&#38; needs.build.result == 'skipped')) &#38;&#38; inputs.run&#95;tooling &#38;&#38; !inputs.images&#95;only &#38;&#38; (inputs.qualification&#95;mode == '' &#124;&#124; inputs.qualification&#95;mode == 'full') }}</code> |  |
| validate | runner ubuntu-26.04 |  | <code>&#36;{{ !inputs.prevalidated }}</code> | [`./scripts/Invoke-ComponentCheck.ps1`](../../scripts/Invoke-ComponentCheck.md) |
| windows | <code>runner &#36;{{ matrix.image }}</code> | linux-matrix, build | <code>&#36;{{ !cancelled() &#38;&#38; needs.linux-matrix.result == 'success' &#38;&#38; (needs.build.result == 'success' &#124;&#124; (inputs.build&#95;artifact != '' &#38;&#38; needs.build.result == 'skipped')) &#38;&#38; !inputs.images&#95;only &#38;&#38; (inputs.qualification&#95;mode == '' &#124;&#124; inputs.qualification&#95;mode == 'full') }}</code> | [`./scripts/Initialize-PowerShellHost.ps1`](../../scripts/Initialize-PowerShellHost.md), [`./scripts/Enable-WindowsSymbolicLinks.ps1`](../../scripts/Enable-WindowsSymbolicLinks.md), [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/Build-Workspace.ps1`](../../scripts/Build-Workspace.md), [`./scripts/Initialize-CiCompanions.ps1`](../../scripts/Initialize-CiCompanions.md), [`./scripts/Initialize-Profilers.ps1`](../../scripts/Initialize-Profilers.md), [`./scripts/Invoke-GitHubCi.ps1`](../../scripts/Invoke-GitHubCi.md), [`./scripts/New-CoreEvidenceBundle.ps1`](../../scripts/New-CoreEvidenceBundle.md), [`./scripts/New-CorePerformanceReport.ps1`](../../scripts/New-CorePerformanceReport.md), [`./scripts/Export-CiFailureDiagnostics.ps1`](../../scripts/Export-CiFailureDiagnostics.md) |

<!-- workflow-generated:end -->

See [companion layout and selective CI](../../README-companion-layout-and-ci.md).

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
