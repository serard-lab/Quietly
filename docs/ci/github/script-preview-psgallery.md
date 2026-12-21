# preview-psgallery.yml

<!-- workflow-source-sha256: 29BD997E7EF4DAF3532E4EFE73727F6953653BA8B464DAE2E2B8608A7740681D -->

## Purpose

Manual generated-preview artifacts after full qualification, without Gallery publication.

## Triggers

Manual dispatch only. Repository/ref condition rejects forks and other branches. This wrapper always supplies publish=false; branch pushes do not call it.

## Qualification and effects

Calls the shared publication/preparation workflow with publication disabled. Full exact-source qualification precedes the generated preview package; its artifact-only version does not modify source manifests or create a release tag. Local unpushed commits are outside a remotely selected ref. Required tooling includes [validated shard execution and complete aggregation](script-tooling-ci.md#shard-execution-boundary).

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/preview-psgallery.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: workflow_dispatch"]
    job_preview["preview"]
    event --> job_preview
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| preview | reuses ./.github/workflows/publish-psgallery.yml |  | <code>&#36;{{ github.repository == 'FrenchExDev2/Quietly' &#38;&#38; github.ref == 'refs/heads/develop' }}</code> |  |

<!-- workflow-generated:end -->

## Scripts and effects

The preview job reuses publish-psgallery.yml with preview_build=true and publish=false. There is no publication input. This wrapper supplies no reusable qualification, so the manual path executes All with matrix profiling. It contains no API key and only prepares artifacts.

The workflow also grants `actions: read`, which reaches the script mutation batches of [tooling-ci.yml](script-tooling-ci.md) in the qualification: they list the seed artifacts of earlier runs. GitHub refuses a whole run at startup when a called job asks for more than its caller grants.

## Validation and limits

The reusable workflow qualifies All and validates the prepared checkpoint and bytes. A later develop head does not invalidate a previously successful checkpoint. No version is published by this wrapper; module release tag pushes use release-tags.yml.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
