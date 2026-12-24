# quietly-readytorun.yml

<!-- workflow-source-sha256: 237CCE34100DF6852CD64CBC3A47140F40C95FC23B8512586FAB6DC46B7B1422 -->

## Purpose

Informational cold-start comparison between the default ReadyToRun build, the baseline, and an IL build of the same revision, the candidate. It is separate from production R2R qualification builds.

Native orchestration and test/smoke steps select checksum-pinned GA PowerShell through the local setup-powershell action. Linux guest images retain their own reviewed lock (7.7.1; Alpine ARM64 built from source). The setup changes only the job PATH; it does not install a machine-wide host or enable optional Preview.

## Triggers

Manual workflow dispatch is informational and offers the optional `aa_control` switch. A PR workflow call with `require_complete` requires a usable A/B report on each target. The benchmark is outside the automatic develop and publication flows.


## .NET SDK source pin

The reviewed setup-dotnet steps read the checked-out global.json through global-json-file, so the CI, publication preparation and manual ReadyToRun jobs follow the selected SDK instead of embedding an old RC string. This source review does not establish hosted execution or full matrix qualification.

The `cache-nuget` action runs only when the benchmark builds its variants locally. Its key names the runner OS and architecture and hashes the project files, `Directory.Packages.props`, `Directory.Build.props` and `global.json`, like every other workflow, so a central package bump renews it. `setup-dotnet` itself caches nothing. Artifact consumers use the SDK to run the comparison and may finish with no NuGet packages directory.

## Measurement and artifacts

Windows and Linux restore pinned Core resources. Manual runs build the ReadyToRun baseline and its IL candidate locally. PR runs download both sets of binaries from the shared producer: the installed build is the baseline, and the candidate is a copy whose slot for the tested RID is IL, so the profiling jobs compile nothing. A `slower` verdict on the first call therefore means that ReadyToRun helps. Windows and native Linux run paired A/B directly by default and save source-bound reports. Instrumentation runs outside timed samples. [Report and dispatch guide](../../README-readytorun_profiling.md)

Linux comparisons wait for the Core image handoff. A PR reuses its workspace producer. A standalone dispatch calls the same producer for Core. The Linux runner verifies the archive or registry image before executing the comparison. [Linux CI images](../linux-images.md)

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/quietly-readytorun.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: workflow_call, workflow_dispatch"]
    job_linux_images["linux-images"]
    job_linux_matrix["linux-matrix"]
    job_readytorun["readytorun"]
    job_readytorun_linux["readytorun-linux"]
    job_linux_matrix --> job_linux_images
    event --> job_linux_matrix
    event --> job_readytorun
    job_linux_matrix --> job_readytorun_linux
    job_linux_images --> job_readytorun_linux
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| linux-images | reuses ./.github/workflows/linux-images.yml | linux-matrix | <code>&#36;{{ !inputs.images&#95;prepared }}</code> |  |
| linux-matrix | runner ubuntu-26.04 |  | default success condition | [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/Select-GitHubCiMatrix.ps1`](../../scripts/Select-GitHubCiMatrix.md) |
| readytorun | runner windows-2025 |  | default success condition | [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/Build-Workspace.ps1`](../../scripts/Build-Workspace.md), [`./scripts/New-IlCandidate.ps1`](../../scripts/New-IlCandidate.md), [`./scripts/Invoke-ColdStartGate.ps1`](../../scripts/Invoke-ColdStartGate.md), [`./scripts/Show-ColdStartReport.ps1`](../../scripts/Show-ColdStartReport.md), [`./scripts/Export-CiFailureDiagnostics.ps1`](../../scripts/Export-CiFailureDiagnostics.md) |
| readytorun-linux | <code>runner &#36;{{ matrix.runner }}</code> | linux-matrix, linux-images | <code>&#36;{{ !cancelled() &#38;&#38; needs.linux-matrix.result == 'success' &#38;&#38; (needs.linux-images.result == 'success' &#124;&#124; (inputs.images&#95;prepared &#38;&#38; needs.linux-images.result == 'skipped')) }}</code> | [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/Build-Workspace.ps1`](../../scripts/Build-Workspace.md), [`./scripts/New-IlCandidate.ps1`](../../scripts/New-IlCandidate.md), [`./scripts/Invoke-ContainerColdStartWorker.ps1`](../../scripts/Invoke-ContainerColdStartWorker.md), [`./scripts/Show-ColdStartReport.ps1`](../../scripts/Show-ColdStartReport.md), [`./scripts/Export-CiFailureDiagnostics.ps1`](../../scripts/Export-CiFailureDiagnostics.md) |

<!-- workflow-generated:end -->

## Scripts and effects

Both checkout paths run `Initialize-CiEnvironment.ps1 -Target GitHub -ContainerRuntime docker` through the `bootstrap` action, which prepares the stable host first, then selects the container runtime and restores the resource archives.
The `linux-matrix` job writes the four native targets with `Select-GitHubCiMatrix.ps1 -TargetsOnly`; the image call receives
them as `matrix_json` and the Linux report job fans out over the same output.
Workspace initialization validates manifests and restores pinned external resources without an
internal source-lock refresh; source-bound benchmark artifacts still identify their actual inputs.
The shared initializer deterministically prepares the ignored runtime key without loading an engine
or starting a daemon. Explicit Docker worker arguments remain overrides; no trigger or blocking
dependency is added. See [environment resolution](../environment.md).

Both preparation paths can reuse resource archives through the shared cache action. Initialization extracts and verifies the pinned files even when the archive cache hits.

Windows runs the comparison directly. Linux rows use native Ubuntu CPU runners and the prepared Docker image. The Linux worker stages the ReadyToRun baseline at its grouped checkout-relative location. Each candidate is built in a fresh RUNNER_TEMP directory and loads the IL engine on the selected RID. Report uploads run after the comparison is attempted, so partial reports can be retained. A strict PR run still requires a complete A/B report. Job failures also export bounded redacted diagnostics for 14 days.

The `linux-matrix` job prepares the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require.

## Validation and limits

Both build variants must complete the requested measurements for strict PR evidence. Inconclusive, faster and slower A/B verdicts are accepted. Failed executions and missing comparisons fail the strict PR check. Optional manual A/A calibration applies the existing control rule before the comparison.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
