# release-tags.yml

<!-- workflow-source-sha256: F43A8633FC6749BD7B4E0D9282DED8A032BE9EAC96622A59DC5649A73CCC50BF -->

## Purpose

Explicit independently versioned business-module releases. Core and Git are enabled by their existing manifests; Vagrant remains disabled. Test modules are never release targets.

Run titles include the triggering module tag. Multiple operator-created tags may produce multiple visible planning runs, but only the batch leader starts the expensive release matrix and packaging build.

## Triggers

Push tags matching Quietly/v* or Quietly.*/v*. The wildcard supplies routing, not permission: the plan discovers the exact owner and requires its publication flag/version. No branch, PR or manual trigger. Only the original repository runs the plan.

## Release routing

The plan validates tag owner/version/publication eligibility and annotated batch membership, then requires the tagged commit on `develop` of origin. A tag on any other commit, such as the head of an unmerged work branch, fails in the plan job: neither the release job nor the Gallery key is reached. A batch leader shares one All qualification and one packaging build; other tag planning runs do not each repeat the expensive matrix. Prepared packages are published in dependency order after validation. Branch/PR/cache-only evidence cannot authorize this path. See [publication boundaries](../execution-model.md#gallery-publication) and [source-change landmarks](../README.md#source-change-landmarks).

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/release-tags.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: push"]
    job_github_release["github-release"]
    job_plan["plan"]
    job_release["release"]
    job_plan --> job_github_release
    job_release --> job_github_release
    event --> job_plan
    job_plan --> job_release
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| github-release | runner ubuntu-26.04 | plan, release | <code>needs.release.result == 'success' &#38;&#38; needs.plan.outputs.is&#95;leader == 'true'</code> | [`./scripts/Initialize-CiEnvironment.ps1`](../../scripts/Initialize-CiEnvironment.md), [`./scripts/Publish-QuietGitHubRelease.ps1`](../../scripts/Publish-QuietGitHubRelease.md) |
| plan | runner ubuntu-26.04 |  | <code>github.repository == 'serard-lab/Quietly'</code> | [`./scripts/Get-QuietReleasePlan.ps1`](../../scripts/Get-QuietReleasePlan.md) |
| release | reuses ./.github/workflows/publish-psgallery.yml | plan | <code>needs.plan.outputs.is&#95;leader == 'true'</code> |  |

<!-- workflow-generated:end -->

## Scripts and effects

Get-QuietReleasePlan derives module/component/version from existing workspace manifests and the script-module identity reader. Invalid, mismatching, disabled and test targets fail before qualification.

With `-DeliveryBranch develop` the plan fetches that branch from origin and stops with `ReleaseRevisionNotOnDeliveryBranch` when it does not contain the tagged commit. `develop` only receives pull requests that passed `Quietly required CI`, so a released commit has always been through that check and its review. The checkout of a tag holds the tagged commit alone; the fetch brings the commits that link the branch to it, without credentials. The tag may name any commit of the branch, not only its head: a later merge into `develop` does not invalidate a tag. This gate decides where a release may start from. It does not replace the All qualification of the tagged revision, which the release job still runs.

The release job passes the exact module and version to publish-psgallery, which runs full All qualification with profiling, verifies the packaging build and publishes one selected immutable package after tag/package validation.

The release job hands `PSGALLERY_API_KEY` to the called workflow by name and passes no other secret. A reusable workflow resolves a secret of its job's environment only when the caller passes that name: left out, the key is an empty string in the publish job, with no error, and `Publish-QuietGallery.ps1` then stops on `PSGALLERY_API_KEY is required in the environment`. The value itself comes from the `psgallery` environment of the called publish job, not from this workflow.

Operator-created annotations declare one batch and exact commit. Every tag run verifies all remote members and their manifest versions, but only its dependency-ordered leader starts qualification and packaging. The leader publishes Core before selected companions through Invoke-QuietGalleryRelease. Followers stop after planning; standalone/manual tags without batch annotations retain independent runs. Collision checks and the no-force policy remain. Git still requires a publicly visible compatible Core dependency; indexing delay can reject Git.

After the entire called Gallery workflow succeeds, github-release runs only for the batch leader. It downloads the exact package and publication-receipt artifact names exported by that workflow, retaining the publishing attempt's identity on a GitHub-only retry. Publish-QuietGitHubRelease checks all local packages and successful Gallery receipts, original repository/push/tag/SHA context and each remote tag's peeled commit. Drafts receive the unchanged nupkg, package-set.json and publication.json; uploaded sizes/SHA-256 are checked before publishing. Preview versions become prereleases and make_latest=false preserves the global latest pointer. Only this separate job requests contents:write with github.token; the called reusable workflow, packaging and Gallery jobs keep contents read-only. The Gallery key is unavailable here. Manual artifact workflows never invoke this tag-only path.

Existing drafts/releases are refused without deletion or replacement. Interrupted uploads leave a draft for deliberate recovery. Partial batch GitHub success has no rollback; Gallery publication is already complete. Inspect remote state before retrying only this job, without repeating Gallery publication. Offline lifecycle/property/malformed-response/mutation fixtures do not establish actual hosted transport or artifact extraction.

The `plan` and `github-release` jobs prepare the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require.

The release job also grants `actions: read`, which reaches the script mutation batches of [tooling-ci.yml](script-tooling-ci.md) in the qualification: they list the seed artifacts of earlier runs. GitHub refuses a whole run at startup when a called job asks for more than its caller grants.

## Validation and limits

Local tests cover dynamic targets, numeric previews, exact versions, disabled targets, local/remote collisions, no-write previews and private bare-remote pushes. `ReleaseTags.Tests.ps1` runs the plan against Git itself from a depth-1 checkout of a tag: a commit that `develop` contains passes, a commit never merged, a commit on another line and a missing branch are refused. `GalleryWorkflows.Tests.ps1` pins the plan command of the workflow, `-DeliveryBranch develop` included. No test starts a hosted tag run. `GalleryPackaging.Tests.ps1` validates Core/Git packages and isolated imports. Hosted execution and actual Gallery availability remain separate evidence. Configure the psgallery environment to allow release tags for both enabled package namespaces (or the reviewed Quietly/v* and Quietly.*/v* patterns). Existing approval protections and PSGALLERY_API_KEY stay in that environment.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
