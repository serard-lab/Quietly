# shared-build.yml

<!-- workflow-source-sha256: 1EB1FE1376F15453402919448D3789384682888339C312FD3EF0AB12A8C43A1C -->

## Purpose

Compiles the Release solution once, on Windows x64, and hands its distributions to every job of the caller as one immutable artifact. A consumer installs the artifact with the `load-ci-build` action, verifies it against its own checkout with `Build-Workspace.ps1 -RequireVerifiedBuild`, and compiles nothing. Only a mutation campaign still compiles, and only its mutants.

## Triggers

Reusable `workflow_call` only:

- [companions-ci.yml](script-companions-ci.md) calls it for a pull request, a push to develop and a manual run, whenever the plan selects a compiled consumer (`run_shared_build`).
- [publish-psgallery.yml](script-publish-psgallery.md) calls it once per release or preview, before qualification; the same artifact then feeds qualification and packaging.

| Input | Effect |
| --- | --- |
| `products` | Precompiles the engine of Core with ReadyToRun for every RID of the catalogue. |
| `baseline` | Also prepares the IL engine publications that the ReadyToRun benchmark compares, as candidates, with the precompiled ones. |
| `use_cache` | Restores and saves the content-addressed build cache (default). Off, the job always compiles. |

The `artifact` output is the ID of the uploaded artifact.

## Scripts and effects

The cache key (`serard-lab-quietly-shared-build-v1`) names the runner OS and architecture, one `hashFiles` of the build inputs and the two variants. No step runs before the lookup: the same inputs give the same key on any commit, and the solution is then restored instead of compiled. `hashFiles` reads the compile inputs that the build manifests verify (`src/**/*.cs`, `src/**/*.csproj`, `Directory.Build.props`, `Directory.Packages.props`, `global.json`, `protocol.json` and the four build scripts), then what the archive adds: the RID catalogue (`runtime-targets.json`, `RuntimeTargets.psm1`), the archive format (`Sync-CiBuildArtifact.ps1`) and this workflow. `CompanionsCi.Tests.ps1` compares these patterns with the closure computed by `Get-QuietBinaryInputs`, so a new kind of compile input cannot stay outside the key.

On a miss, the job restores packages, runs `Build-Workspace.ps1` with the selected variants and exports the libraries with [Sync-CiBuildArtifact](../../scripts/Sync-CiBuildArtifact.md). On a hit, `Sync-CiBuildArtifact.ps1 -Mode Rebind` rebinds the verified archive to the current commit, keeping the baseline variant checked. Either path then verifies the archive's revision and checksum and uploads it for the run (`serard-lab-quietly-shared-build-<sha>-attempt<n>`, seven days). Only a miss saves the cache, in the scope of the run: a pull request saves into its own scope, a push to develop into the scope of develop, which every pull request to develop can also read.

## Validation and limits

A release passes `use_cache: false`: it compiles the tagged sources itself and never restores an archive saved by another run. Each consumer still checks the build manifests against its own sources and fails with `RequiredVerifiedBuildMissing` when they differ. The artifact name is unique per run and attempt, so a caller calls this workflow at most once per run. Only a hosted run proves the cache hit across scopes and the timing of the consumers.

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
| build | runner windows-2025 |  | default success condition | [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/lib/RuntimeTargets.psm1`](../../scripts/lib/RuntimeTargets.md), [`./scripts/Build-Workspace.ps1`](../../scripts/Build-Workspace.md), [`./scripts/Sync-CiBuildArtifact.ps1`](../../scripts/Sync-CiBuildArtifact.md) |

<!-- workflow-generated:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
