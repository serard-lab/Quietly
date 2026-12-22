# sync-credits-check.yml

<!-- workflow-source-sha256: 947C8F5BDB9666FBD66E0FF8D7957873AF2496223EA7970C47BA68E84A4AF230 -->

## Purpose

Read-only validation of aggregate credits and mandatory documentation footers.

## Triggers

PR/develop path filters cover documentation, root READMEs, module license credits, CREDITS.md, the relevant generator/project scripts and these credits workflows. A draft pull request runs no job; marking it **Ready for review** starts the check. Manual dispatch is available. A newer push to the same pull request cancels the run in progress; develop and manual runs always finish.

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/sync-credits-check.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: pull_request, push, workflow_dispatch"]
    job_check["check"]
    event --> job_check
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| check | runner ubuntu-26.04 |  | <code>&#36;{{ !github.event.pull&#95;request.draft }}</code> | [`./scripts/Sync-Credits.ps1`](../../scripts/Sync-Credits.md), [`./scripts/Sync-DocsCredits.ps1`](../../scripts/Sync-DocsCredits.md) |

<!-- workflow-generated:end -->

## Scripts and effects

The check job calls Sync-Credits and Sync-DocsCredits without Apply, using contents:read and no persisted checkout credentials.

The `check` job prepares the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require.

## Validation and limits

Missing or stale generated content fails rather than being repaired silently. The shared Invoke-WorkspaceChecks registry runs these same gates for commit preparation and automation checks; none establishes semantic documentation accuracy.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
