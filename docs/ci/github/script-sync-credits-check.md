# sync-credits-check.yml

<!-- workflow-source-sha256: B3E600E03280C3B57FCF0FE234150468CF4A0CAE26E8FFCF43CC815BF8735D95 -->

## Purpose

Read-only validation of aggregate credits and mandatory documentation footers, on request.

## Triggers

Manual dispatch only, on the chosen branch. A pull request and a push to `develop` no longer start it: the `source-checks` job of [companions-ci.yml](script-companions-ci.md) runs the same two checks (`DocsCredits`, `Credits`) with the rest of the shared registry, on every run and whatever changed. The path-filtered run duplicated them.

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/sync-credits-check.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: workflow_dispatch"]
    job_check["check"]
    event --> job_check
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| check | runner ubuntu-26.04 |  | default success condition | [`./scripts/Sync-Credits.ps1`](../../scripts/Sync-Credits.md), [`./scripts/Sync-DocsCredits.ps1`](../../scripts/Sync-DocsCredits.md) |

<!-- workflow-generated:end -->

## Scripts and effects

The check job calls Sync-Credits and Sync-DocsCredits without Apply, using contents:read and no persisted checkout credentials.

The `check` job prepares the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require.

## Validation and limits

Missing or stale generated content fails rather than being repaired silently. The shared Invoke-WorkspaceChecks registry runs these same gates for commit preparation and in `source-checks`; none establishes semantic documentation accuracy. `test/scripts/integration/workflows/WorkflowHygiene.Tests.ps1` asserts that this workflow has no trigger but `workflow_dispatch`, and that `source-checks` is the only job started by a pull request or a push that runs the registry or these two scripts.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
