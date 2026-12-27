# Qualification on GitHub

[Tests and qualification](README-qualification.md) · [Local tests and reports](README-qualification-local.md) · [CI map](ci/README.md)

Use this guide to follow a pull request, a develop push, a manual run or a release tag from the impact plan through the final qualification receipt. GitHub prepares the build outputs and runs the selected test companions. Windows uses native runners and Linux uses verified Docker images.

## Triggers and suite selection

The [Companions workflow](../.github/workflows/companions-ci.yml) plans product qualification and calls the [shared Windows and Linux matrix](../.github/workflows/ci.yml).

- A PR uses its complete diff to select the affected groups. Core changes also request dependent integration smokes. Project references, central package consumers and inherited build files determine the affected build scope. Unclassified shared inputs request a broader product and tooling scope with a reason in the plan.
- A push to `develop` computes a fresh before/after plan. Verified results from the same source tree may be reused in the supported scope. The plan names the selected actions and evidence. The unconditional `Quietly required CI` check reports the required scope, including intentional documentation-only omissions.
- Manual dispatch of `companions-ci.yml` accepts `suites` (one or more suite names, `Tooling` or the default `all`). The reusable or manually dispatched `ci.yml` accepts a single `suite`, defaulting to `All`.
- The [release tag workflow](../.github/workflows/release-tags.yml) selects release packages. [Gallery packaging](../.github/workflows/publish-psgallery.yml) requires current-run, current-attempt `All` evidence for the exact revision before rebuilding and checking the distributions. [The release guide](README-preview-releases.md) covers publication and artifact-only previews.

`All` expands to Core, Git and Vagrant through the [CI catalogue](scripts/lib/CiCompanions.md). Core runs before bounded independent companion workers. Core.Tests uses scripted Git-status fixtures and can run without the Git product module. A suite can declare tool or product prerequisites while executing only its own runner.

[Tooling](../.github/workflows/tooling-ci.yml) has its own scope. The `source-checks` job of the entry workflow runs the shared check registry (script documentation, workflow receipts, credits and the other repository contracts) on every pull request and develop push. A path-filtered [workflow map check](../.github/workflows/scripts-docs-check.yml) covers the diagrams. Check the impact plan to see which product suites actually ran.

## Profiling reports and manual PR runs

PR scopes declaring Core evidence request collect_performance=true. Core profiling runs across four GA Windows combinations and four Linux containers; explicitly selected next-version Preview adds two Windows combinations. A separate instrumented pass collects PowerShell line profiles and CLR traces outside the ordinary benchmark samples. The `Readable performance evidence for the complete matrix` job verifies the eight production evidence bundles (ten with Preview) and uploads `serard-lab-quietly-performance-results-<sha>-<suite>`, containing standalone `PERFORMANCES_RESULTS.html`, Markdown, JSON and integrity metadata. Download the artifact from the workflow run's **Artifacts** section and open the HTML locally. Raw profiles remain in the per-environment evidence artifacts. Missing or failed evidence prevents Core qualification; a partial report does not establish a completed matrix.

The profiling tools themselves are `scripts/` modules. The script tests and the PSMutant campaign of [tooling-ci.yml](ci/github/script-tooling-ci.md) qualify them, outside the product timing runners, and they never replace Core's selected eight- or ten-target profiling evidence. `collect_performance` controls the matrix pass. Use the [local profiling procedure](README-qualification-local.md#core-performance-evidence-and-profiling) for a focused instrumented workload. Keep profiler instrumentation outside A/A and A/B timing samples to avoid measuring the profiler's overhead as product performance.

To obtain profiling plus A/B evidence for a PR:

1. Push the intended commits to the PR branch. Matching changes automatically start the qualification/profiling workflow; the pushed revision must include this configuration.
2. Manually dispatch `quietly-readytorun.yml` on that same pushed branch. It runs paired A/B between the ReadyToRun baseline and an IL candidate built from the selected revision. Enable `aa_control` for an A/A calibration before the comparison.
3. Check the source revision of both runs, then link the manual run in the PR. A PR-triggered run can use GitHub's merge ref, whereas manual dispatch tests the selected branch/tag; these are distinct checkout identities. The manual A/B run is informational and is not an automatic PR qualification dependency.

From the workspace root, the second step is:

```powershell
./scripts/Invoke-RemoteWorkflow.ps1 -Repository serard-lab/Quietly -Workflow quietly-readytorun.yml -Ref '<pushed-pr-branch>'
```

Replace the ref with the pushed PR branch. To rerun qualification manually as a separate run, use the same command with `-Workflow ci.yml`; that workflow defaults to `All` and `collect_performance=true`. To avoid duplicate qualification costs, the automatic PR run is normally sufficient.

In GitHub, open **Actions**, choose **Quietly ReadyToRun profiling**, click **Run workflow** and select the PR branch. For manual qualification choose **Quietly PR**, keep `suite=All` and `collect_performance` enabled. Dispatch requires the workflow to exist on the default branch, but the selected ref need not be `develop`. See [manual dispatch](scripts/Invoke-RemoteWorkflow.md) and [the A/B report guide](README-readytorun_profiling.md#manual-github-runs-and-pr-evidence).

## How a qualification job executes

```mermaid
flowchart TD
    P[PR requiring product qualification] --> S[Plan selects suites]
    S --> B[Build or restore the PR distributions]
    B --> A[Upload revision-bound build artifact]
    S --> I[Prepare Linux images]
    A --> C[Shared ci.yml consumes build artifact]
    I --> C
    C --> W[Four GA Windows combinations; two Preview rows only on opt-in]
    C --> L[Select four native Linux targets]
    W --> WT[Run selected tests on Windows runner]
    L --> FT[Restore NuGet and stage tests inside Docker]
    WT --> G[Require Windows, Linux and declared evidence]
    FT --> G
    G --> Q[Revision-bound qualification receipt]
```

When a PR needs compiled outputs, a Windows x64 producer runs the common build entry point or restores an archive for the same checkout SHA and build variants. Every consumer downloads the same run's immutable artifact. Develop, standalone and release runs use their own build paths. [Companions workflow contract](../docs/ci/github/script-companions-ci.md)

The common build entry point is [Build-Workspace.ps1](../scripts/Build-Workspace.ps1):

1. Verify build prerequisites and declared portable outputs.
2. Compile the selected dependency closure once. The PR producer and All build `Quietly.slnx`; scoped standalone builds use an owned scoped solution. Undeclared cross-project references fail before compilation. `Directory.Build.props` treats compiler warnings as errors.
3. Prepare the declared portable distributions with `dotnet publish --no-build`. [Get-QuietWorkspaceBuildProjects](../docs/README-workspace-projects.md#compiled-distributions) supplies the project/framework/output values from inert manifest declarations.
4. Build the engine's architecture-specific distributions and requested ReadyToRun slots separately, preserving their integrity receipts.

The workflow then calls [Invoke-GitHubCi.ps1](../scripts/Invoke-GitHubCi.ps1) with the selected suite and `-SkipBuild`. **`-SkipBuild` skips rebuilding, not testing.** Existing binaries must still match their sources and integrity manifests. `Build-Workspace.ps1 -SolutionOnly` only compiles; it neither prepares all packaged distributions nor runs tests.

Without a fallback image argument, the GitHub entry calls [Invoke-TestWorker.ps1](../scripts/Invoke-TestWorker.ps1) in the current runner/job-container PowerShell process. For Docker fallback, it calls [Invoke-ContainerWorker.ps1](../scripts/Invoke-ContainerWorker.ps1), which stages the prepared workspace and invokes the same GitHub entry inside the guest.

The worker resolves the suite through [WorkspaceProjects](../scripts/lib/WorkspaceProjects.psm1), imports its test companion with `-DisableNameChecking`, and invokes the declared runner. It records case progress, passed/failed counts and a terminal summary. Importing a companion or compiling its projects is not equivalent to executing that runner.

## Where Windows tests run

Each selected suite has four required native Windows combinations. `run_preview=true` explicitly adds two next-version Preview combinations; the default is false. For **each** of `win-x64` on `windows-2025` and `win-arm64` on `windows-11-arm`, the workflow runs:

- GA PowerShell 7.7.0 / CLR 11 with `Process`: the engine runs in a separate .NET 11 process.
- GA PowerShell 7.7.0 / CLR 11 with `InProcess`: the engine uses its .NET 11 build in PowerShell.
- Optional next-version Preview with `InProcess`: only a published release newer than GA is accepted. The current announced 7.8.0-preview.1 has no published archives, so opt-in fails explicitly until the lock is refreshed.

Each native Windows job selects its checksum-pinned PowerShell host, verifies the required distributions and executes the selected suite. The source of exact host versions and archive checksums is [build/powershell-hosts.lock.json](../build/powershell-hosts.lock.json), with the expected versions/modes declared in [the Windows matrix](../.github/workflows/ci.yml).

The host CLR, engine hosting mode and compiled test executable framework are separate facts. In particular, the C# companion executables target .NET 11, and every Linux guest runs PowerShell 7.7.1 on CLR 11. The SDK comes from [global.json](../global.json).

## Where Linux tests run

Each selected suite has four native Linux targets:

- Debian x64, `linux-x64`, on an `ubuntu-26.04` runner.
- Alpine x64, `linux-musl-x64`, on an `ubuntu-26.04` runner.
- Debian ARM64, `linux-arm64`, on an `ubuntu-24.04-arm` runner.
- Alpine ARM64, `linux-musl-arm64`, on an `ubuntu-24.04-arm` runner.

The runner is the Ubuntu machine providing the CPU and Docker host. Debian/Alpine is the **guest environment where the tests execute**. ARM64 rows use ARM64 runners; an x64 execution is not accepted as ARM64 qualification. Every guest runs GA 7.7.1 / CLR 11: the Microsoft archive on Debian and Alpine x64, and a build from the GA sources on Alpine ARM64, for which Microsoft publishes no archive. Linux does not repeat the Windows Stable/Preview/Process matrix. Image and host pins are in [build/ci-images.lock.json](../build/ci-images.lock.json).

The Ubuntu runner loads the verified image for its target. On a PR, it downloads the compiled distributions and restores the selected NuGet package graph locally for offline staging. The worker copies sources, distributions, build policy and restored package inputs into an owned container and runs the tests with `--network none`. It verifies the guest's terminal report, real exit code and RID.

PR runs do not publish toolchain/consumer images. The image-publication jobs are restricted to the upstream `develop` push/manual conditions. Skipping those publication jobs does not skip the selected Linux tests: selection and execution have explicit dependency conditions. See [the execution model](../docs/ci/execution-model.md) and [Linux images](../docs/ci/linux-images.md).

## What tests execute

Companion runners execute both PowerShell cases and their compiled C# programs:

- Core invokes `Quietly.Engine.Tests.dll` and its PowerShell cases, including functional integration evidence.
- Git invokes `Quietly.Git.Parser.Tests.dll` and its PowerShell fixtures. Selected C# mutation catalogues are additionally enabled in Windows x64 Preview.
- Vagrant, when selected directly or through `All`, exercises parser/handler fixtures without requiring a real Vagrant provider. Real-provider smoke checks are separate opt-in runs.

The compiled programs are custom executable assertion runners, not a `dotnet test` discovery step. The shared worker evaluates their returned results. Adding a test project to the solution ensures it compiles; executing its tests still requires wiring it into its companion runner.

Core is a mixed suite: pure logic, temporary files/repositories, child processes, properties, malformed-input corpora and targeted mutations. It is not a unit-only suite. The focused `Integration` mode selects the import/performance workload, not every case with integration effects. See [test boundaries](../docs/testing/commit-workspace.md) and [suite scopes](README-qualification-local.md#local-suites).

`tooling-ci.yml` runs repository automation, functional RunProfiles, Distribution using the prepared outputs, a separate Core build/suite without the Git module, and the two mutation shards plus completion. Product rows do not repeat these packaging/tooling campaigns. Nine enabled Git mutation catalogues run in isolated process batches capped at two; each restores dependencies once and resets/recompiles pristine sources for every mutant. See [scheduling and mutations](../docs/ci/scalable-companions.md).

## Qualification scope and exclusions

- GitHub execution passes `-SkipTty`: native TTY/PTY execution and the standalone C property/fuzz/mutation campaigns are **excluded**, not successful by implication.
- Core/All requires the combined profiling report described above. Git/Vagrant-only scopes expect profiling to be skipped.
- Actual Vagrant-provider and interactive-console checks are not ordinary PR matrix tests.
- A filtered `-Case` run or a stopped/incomplete campaign establishes only its reported development scope.
- Eight production environments (ten with explicitly selected Preview) describe the configured scope; they do not establish completed successes. Several selected companions share one matrix; All runs Core before bounded independent companion workers. Setup/build failures can prevent tests from starting.
- Successful job execution is distinct from repository branch-protection settings. A qualification receipt does not establish which checks GitHub requires before merge.

The shared gate requires Windows and selected Linux paths, combined profiling for scopes declaring Core evidence, and tooling when requested. It emits `qualified_sha` only after acceptance and records revision, Git tree, run/attempt and TTY exclusion. A manual profiling opt-out leaves Core qualification incomplete.

## How to tell whether a GitHub job really tested

Open the PR's checks and expand the relevant workflow:

1. Identify the `Quietly Companions` impact plan, selected suites and Windows host/RID or Linux target. For manual/release runs, inspect explicit caller inputs.
2. Check the build step separately from `Run selected suites ...`. Build success with a failed/skipped test step is not a passing test suite.
3. For Linux, inspect selection and the matching `Linux job container` or `Linux Docker fallback` job. Do not infer test coverage from image preparation/publication jobs.
4. Read case progress and the saved `summary.json` / suite reports. Inspect the uploaded evidence and, on failure, bounded diagnostic artifacts. The fallback worker preserves guest status, exit and identity evidence.
5. Check `linux-result` and the final qualification gate. An in-progress, skipped, cancelled or failed required path is not qualified.

The shared workflow uploads per-target Core evidence and combined performance reports with 30-day retention. Other artifacts have workflow-specific retention. Read the suite's terminal report together with the qualification receipt at `artifacts/qualification-gate/receipt.json`. Tooling and mutation artifacts record their own scope, SHA, shard and attempt. Save the evidence you need before it expires.

## Manual workflows outside the required gate

[ReadyToRun profiling](../.github/workflows/quietly-readytorun.yml) compares one Windows x64 target and four Debian/Alpine Linux targets. Inspect the measured intervals and any requested A/A control in the uploaded reports.

The [full Git qualification workflow](../.github/workflows/qualification.yml) expects a self-hosted Linux x64 Podman/KVM runner and `QUIETLY_QUALIFICATION_CONFIG`. Its [runner](../scripts/Invoke-GitQualification.ps1) reports inventory gaps and currently ends with `QualificationRunnerNotImplemented` after valid prerequisites. Passing Git companion cases cover their reported scenarios.

[Invoke-RemoteWorkflow](scripts/Invoke-RemoteWorkflow.md) lists recent runs with `-Status` or dispatches with `-Ref`. [Watch-GitHubRun](scripts/Watch-GitHubRun.md) monitors an existing `-RunId`.

See [the PR checklist and scripted merge guide](../docs/README-pull-request-ci.md) to request additional validation and confirm its current result.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
