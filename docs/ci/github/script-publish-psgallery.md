# publish-psgallery.yml

<!-- workflow-source-sha256: 7A1D4648D6CC0BE4AA7AB134EE8704D0D57DC610E5FFFDF1A554188D7916C42F -->

## Purpose

Prepare one selected package or annotated batch after exact-revision qualification and optionally publish those same verified bytes for a matching tag push. A batch shares qualification and the packaging build, validates every module first, then publishes in dependency order.

## Triggers

workflow_call accepts module (alias/full name), version, publication intent, qualified_sha and the legacy Core-only generated-preview artifact mode, and one optional secret, `PSGALLERY_API_KEY`. workflow_dispatch accepts module/version for artifacts only. Independent tag refs have independent concurrency groups, so different module/version requests do not replace one another's pending runs.

## Qualification, preparation and publication

The `build` job calls [shared-build.yml](script-shared-build.md) with `use_cache: false`: Windows compiles the tagged sources once, with every ReadyToRun RID, and restores no archive from another run. Current-run/current-attempt All evidence must match the exact source revision; otherwise the workflow runs All on that artifact. Develop same-tree reuse cannot substitute for release evidence. The `package` job installs the same artifact, verifies its build manifests against the checkout with `Build-Workspace.ps1 -RequireVerifiedBuild` and validates packaging outputs before preparing the selected package or batch: the packages carry the exact distributions that were qualified. The packaging job restores NuGet packages through the `cache-nuget` action; `setup-dotnet` caches nothing.

Workspace initialization validates discovered manifests and pinned external resources. Internal
sources require no committed workspace lock. Package manifests and package-set.json retain
actual source identities with available Git revision/tree and dirty state, while existing binary
and exact-revision qualification checks remain required.

Publication downloads those prepared nupkg files and verifies versions, hashes and the qualified checkpoint without rebuilding. Only a matching original-repository module-tag release with publication intent can use the protected PSGallery environment. Manual dispatch and generated-preview requests create artifacts. Batch members are validated first, then published in dependency order. Core/Git eligibility comes from manifests; tests and disabled Vagrant are excluded. See the [publication diagram](../execution-model.md#gallery-publication).

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/publish-psgallery.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: workflow_call, workflow_dispatch"]
    job_build["build"]
    job_checkpoint["checkpoint"]
    job_package["package"]
    job_publish["publish"]
    job_qualification["qualification"]
    job_reuse_qualification["reuse-qualification"]
    event --> job_build
    job_qualification --> job_checkpoint
    job_reuse_qualification --> job_checkpoint
    job_checkpoint --> job_package
    job_build --> job_package
    job_checkpoint --> job_publish
    job_package --> job_publish
    job_build --> job_qualification
    event --> job_reuse_qualification
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| build | reuses ./.github/workflows/shared-build.yml |  | default success condition |  |
| checkpoint | runner ubuntu-26.04 | qualification, reuse-qualification | <code>&#36;{{ !cancelled() &#38;&#38; (needs.qualification.result == 'success' &#124;&#124; needs.reuse-qualification.result == 'success') }}</code> |  |
| package | runner windows-2025 | checkpoint, build | <code>&#36;{{ !cancelled() &#38;&#38; needs.checkpoint.result == 'success' &#38;&#38; needs.checkpoint.outputs.qualified&#95;sha == github.sha &#38;&#38; needs.build.outputs.artifact != '' }}</code> | [`./scripts/Initialize-PowerShellHost.ps1`](../../scripts/Initialize-PowerShellHost.md), [`./scripts/Enable-WindowsSymbolicLinks.ps1`](../../scripts/Enable-WindowsSymbolicLinks.md), [`./scripts/Initialize-Workspace.ps1`](../../scripts/Initialize-Workspace.md), [`./scripts/lib/RuntimeTargets.psm1`](../../scripts/lib/RuntimeTargets.md), [`./scripts/Build-Workspace.ps1`](../../scripts/Build-Workspace.md), [`./scripts/Invoke-GitHubCi.ps1`](../../scripts/Invoke-GitHubCi.md), [`./scripts/Invoke-QuietGalleryRelease.ps1`](../../scripts/Invoke-QuietGalleryRelease.md), [`./scripts/New-QuietPreviewPackage.ps1`](../../scripts/New-QuietPreviewPackage.md), [`./scripts/New-QuietGalleryPackage.ps1`](../../scripts/New-QuietGalleryPackage.md), [`./scripts/Publish-QuietGallery.ps1`](../../scripts/Publish-QuietGallery.md), [`./scripts/Export-CiFailureDiagnostics.ps1`](../../scripts/Export-CiFailureDiagnostics.md) |
| publish | runner windows-2025 | checkpoint, package | <code>&#36;{{ !cancelled() &#38;&#38; inputs.publish == true &#38;&#38; inputs.preview&#95;build != true &#38;&#38; github.repository == 'serard-lab/Quietly' &#38;&#38; github.event&#95;name == 'push' &#38;&#38; startsWith(github.ref, 'refs/tags/Quietly') &#38;&#38; needs.checkpoint.result == 'success' &#38;&#38; needs.checkpoint.outputs.qualified&#95;sha == github.sha }}</code> | [`./scripts/Initialize-PowerShellHost.ps1`](../../scripts/Initialize-PowerShellHost.md), [`./scripts/Enable-WindowsSymbolicLinks.ps1`](../../scripts/Enable-WindowsSymbolicLinks.md), [`./scripts/Invoke-QuietGalleryRelease.ps1`](../../scripts/Invoke-QuietGalleryRelease.md), [`./scripts/Publish-QuietGallery.ps1`](../../scripts/Publish-QuietGallery.md), [`./scripts/Get-QuietReleasePlan.ps1`](../../scripts/Get-QuietReleasePlan.md) |
| qualification | reuses ./.github/workflows/ci.yml | build | <code>inputs.qualified&#95;sha == ''</code> |  |
| reuse-qualification | runner ubuntu-26.04 |  | <code>inputs.qualified&#95;sha != '' &#38;&#38; inputs.qualified&#95;sha == github.sha</code> | [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/Assert-QualificationReceipt.ps1`](../../scripts/Assert-QualificationReceipt.md) |

<!-- workflow-generated:end -->

## Scripts and effects

Qualification requests All with collect_performance=true, or validates a downloaded current-run/current-attempt All receipt matching github.sha. The checkpoint normalizes the successful path before package/publish jobs.

Both Windows jobs prepare the stable PowerShell host themselves and ask `cache-resources` for its archive (`host-channel: stable`). They then run [Enable-WindowsSymbolicLinks](../../scripts/Enable-WindowsSymbolicLinks.md), like every Windows job. The qualification receipt check reads the revision, run and attempt from the runner environment, not from expressions pasted into the script.

The Windows packaging job follows global.json, builds verified Release ReadyToRun distributions, tests the exact packaging build and calls New-QuietGalleryPackage with the selected module. Package artifacts include module/version/SHA/attempt in their identity. Git includes its parser outputs and Core dependency; Core includes its RID/CLR payloads. Generated run/attempt preview artifacts remain Core-only and cannot publish. A generated preview is then installed outside the checkout with `audit/Probe-GalleryInstall.ps1`, which must load the packaged Core at the planned version, without Git, and run its engine.

The publish job requires original-repository push/tag context, explicit publication intent, no generated-preview mode and successful exact-revision qualification. It downloads the exact artifact, validates module/version/GUID/dependencies/binaries, re-resolves the tag against its owning source manifest and requires tag module/version to match the prepared plan. Only then does Publish-QuietGallery publish through the psgallery environment. Its key is the `PSGALLERY_API_KEY` secret of that environment. The workflow declares it as an optional `workflow_call` secret and the tag caller passes it by name; only the publish job, which names the environment, receives a value. Every other job, the preview caller and a manual dispatch read an empty string, as long as the key exists nowhere but in the environment. Pull requests, branches, forks and manual dispatch cannot publish. No current develop HEAD lookup or automatic retry occurs.

The reusable workflow exports the exact package artifact name and the publication receipt artifact name from the job/attempt that actually published Gallery packages. The tag-only caller uses these outputs for its separate github-release job; retrying that job alone does not substitute a newer attempt number for an existing artifact. This reusable workflow keeps contents read-only, including for manual artifact callers. The tag caller's GitHub job alone requests contents:write. No build or Gallery publication is repeated.

Existing releases/drafts are refused without replacement. Interrupted uploads leave a draft and fail the GitHub job; Gallery remains published. Inspect existing remote state before retrying only the GitHub job. Partial multi-module GitHub success has no rollback. Offline lifecycle/property/malformed-response/mutation fixtures do not establish real transport or hosted artifact layout.

The `reuse-qualification` job prepares the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require. For the same reason, the `package` and `publish` jobs select their own stable host right after its archive cache, before their first repository script.

The qualification job also grants `actions: read`, which reaches the script mutation batches of [tooling-ci.yml](script-tooling-ci.md) through `ci.yml`: they list the seed artifacts of earlier runs. GitHub refuses a whole run at startup when a called job asks for more than its caller grants.

## Validation and limits

Local policy tests cover event boundaries and discovered targets; `test/scripts/integration/entrypoints/GalleryPackaging.Tests.ps1` checks independent Core/Git packages, isolated imports/handlers and dependency-ordered publication with doubles. The validated release_tags input routes one annotated batch through one All qualification and packaging build. Invoke-QuietGalleryRelease validates every package before publishing any, in dependency order; followers stop after planning. Standalone tags retain their own runs. Git requires a publicly visible compatible Core dependency; indexing delay remains a boundary without retry or bypass. New targets require declarations and qualification. Environment rules/keys remain external. ValidateOnly and preparation do not publish.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
