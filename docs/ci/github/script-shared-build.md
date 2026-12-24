# shared-build.yml

<!-- workflow-source-sha256: 14153FA9D0F08A144BC69901D685938EAFAA9245120217511E5B185D3CA60EE7 -->

## Purpose

The one place where the workflows compile the Release solution. A call builds on one runner and hands the distributions to every job of the caller as one immutable artifact. A consumer names the calling job in its `needs`, installs the artifact with the `load-ci-build` action, verifies it against its own checkout with `Build-Workspace.ps1 -RequireVerifiedBuild`, and compiles nothing. Only a mutation campaign still compiles, and only its mutants. `CompanionsCi.Tests.ps1` fails when any other workflow job compiles product code, or installs a build whose producer it does not need.

A build holds every variant of its host, so no consumer needs a second one:

| Runner | Content | Used by |
| --- | --- | --- |
| `windows-2025` | the engine precompiled with ReadyToRun for the six RIDs, and the six IL engine publications of the ReadyToRun benchmark | every job; it is the build that is qualified and published |
| `ubuntu-26.04` | the default build of a Linux host: the four Linux RIDs with ReadyToRun, the Windows ones as IL | the Linux row of `engine-coverage`: coverlet instruments a module only where the sources its symbols name exist |

## Triggers

Reusable `workflow_call` only:

- [companions-ci.yml](script-companions-ci.md) calls it for a pull request, a push to develop and a manual run: `build-windows` when the plan selects a compiled consumer (`run_shared_build`), `build-linux` when it measures the engine coverage (`run_engine_coverage`).
- [publish-psgallery.yml](script-publish-psgallery.md) calls it once per release or preview, before qualification; the same artifact then feeds qualification and packaging.
- [ci.yml](script-ci.md) and [quietly-readytorun.yml](script-quietly-readytorun.md) call it once in a run that no caller gave a build, such as a manual one.

| Input | Effect |
| --- | --- |
| `runner` | Runner that compiles, `windows-2025` by default. |
| `use_cache` | Restores and saves the content-addressed build cache (default). Off, the job always compiles. |

The `artifact` output is the ID of the uploaded artifact.

## Scripts and effects

The cache key (`serard-lab-quietly-shared-build-v1`) names the runner OS and architecture and one `hashFiles` of the build inputs. No step runs before the lookup: the same inputs give the same key on any commit, and the solution is then restored instead of compiled. `hashFiles` reads the compile inputs that the build manifests verify (`src/**/*.cs`, `src/**/*.csproj`, `Directory.Build.props`, `Directory.Packages.props`, `global.json`, `protocol.json` and the four build scripts), then what the archive adds: the RID catalogue (`runtime-targets.json`, `RuntimeTargets.psm1`), the archive format (`Sync-CiBuildArtifact.ps1`) and this workflow. `CompanionsCi.Tests.ps1` compares these patterns with the closure computed by `Get-QuietBinaryInputs`, so a new kind of compile input cannot stay outside the key.

On a miss, the job restores packages, runs `Build-Workspace.ps1` with every variant of its host and exports the libraries with [Sync-CiBuildArtifact](../../scripts/Sync-CiBuildArtifact.md). On a hit, `Sync-CiBuildArtifact.ps1 -Mode Rebind` rebinds the verified archive to the current commit, checking that the archive holds the IL publications on Windows. Either path then verifies the archive's revision and checksum and uploads it for the run (`serard-lab-quietly-shared-build-<os>-<sha>-attempt<n>`, seven days). Only a miss saves the cache, in the scope of the run: a pull request saves into its own scope, a push to develop into the scope of develop, which every pull request to develop can also read.

## Validation and limits

A release passes `use_cache: false`: it compiles the tagged sources itself and never restores an archive saved by another run. Each consumer still checks the build manifests against its own sources and fails with `RequiredVerifiedBuildMissing` when they differ. The artifact name is unique per runner OS, run and attempt, so a caller calls this workflow at most once per OS and run. Only a hosted run proves the cache hit across scopes and the timing of the consumers.

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/shared-build.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: workflow_call"]
    job_build["build"]
    event --> job_build
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| build | <code>runner &#36;{{ inputs.runner }}</code> |  | default success condition | [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/lib/RuntimeTargets.psm1`](../../scripts/lib/RuntimeTargets.md), [`./scripts/Build-Workspace.ps1`](../../scripts/Build-Workspace.md), [`./scripts/Sync-CiBuildArtifact.ps1`](../../scripts/Sync-CiBuildArtifact.md) |

<!-- workflow-generated:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
