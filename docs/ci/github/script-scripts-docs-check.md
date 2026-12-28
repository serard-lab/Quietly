# scripts-docs-check.yml

<!-- workflow-source-sha256: 0B09D9A3C7D20D72E9584949F18E9279FA38156A4FFF298E3451FE7C5EB1D798 -->

## Purpose

Checks the tracked workflow map. Its one job, `diagrams`, regenerates the navigable Mermaid map, uploads it and compares it with the tracked copy. No other job or check compares that map.

The workflow keeps its name, but it no longer runs the shared check registry. Its former `check` job ran the registry a second time beside the `source-checks` job of [companions-ci.yml](script-companions-ci.md), which runs it on every pull request and develop push. That job is removed.

## Triggers

Pull requests and pushes to `develop` use the same path filters, which name what the map is generated from and what generates it:

| Path | Why |
| --- | --- |
| `.github/workflows/**`, `.github/actions/**` | the workflows and local actions that the map draws |
| `docs/README-github-workflows-diagrams.md` | the tracked copy |
| `docs/ci/github/**` | the contract that the map links each workflow to, when the file exists |
| `docs/scripts/**` | the doc that the map links each script of a step to, when the file exists |
| `scripts/**` | the source that such a link falls back to without a doc; the exporter and its libraries |
| `CREDITS.md` | the credits block of the map, written when the file exists |
| `src/Core/src/Quietly/resources/**` | the pinned YAML parser |
| `build/powershell-hosts.lock.json` | the PowerShell host of the job |

A change outside these paths cannot change the map, and starts no run. A draft pull request runs no job; marking it **Ready for review** starts the check. Manual dispatch is also available. A newer push to the same pull request cancels the run in progress; develop and manual runs always finish.

## Checked scope

The generated map against the tracked `docs/README-github-workflows-diagrams.md`, and nothing else. The job runs no workspace check, no test and no product campaign. Script docs, workflow receipts, graphs and index, script layout, ScriptAnalyzer and credits are checked by `source-checks`: see [Invoke-WorkspaceChecks](../../scripts/Invoke-WorkspaceChecks.md).

<!-- grouped-layout-review:begin -->
## Grouped source layout

Reviewed module/test paths use src/<group>/src and src/<group>/test. Module identities, source-bound integrity checks, current-run qualification requirements and publication boundaries remain unchanged. See [the companion layout contract](../../README-companion-layout-and-ci.md).
<!-- grouped-layout-review:end -->

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/scripts-docs-check.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: pull_request, push, workflow_dispatch"]
    job_diagrams["diagrams"]
    event --> job_diagrams
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| diagrams | runner ubuntu-26.04 |  | <code>&#36;{{ !github.event.pull&#95;request.draft }}</code> | [`./scripts/Export-GitHubWorkflowMap.ps1`](../../scripts/Export-GitHubWorkflowMap.md) |

<!-- workflow-generated:end -->

## Scripts and effects

`setup-powershell` first restores the archive of the pinned stable host, keyed by OS, architecture and host lock. `cache-resources` then reuses the NuGet resource archives, keyed by OS and resource-lock hash. The job restores no test tool and no ScriptAnalyzer findings: it runs neither.

The `diagrams` job runs the exporter against the checked-out workflow and action YAML. It writes `docs/README-github-workflows-diagrams.md` in the job checkout and uploads it as `serard-lab-quietly-github-workflows-diagrams`. The job fails when the newly generated file differs from the checked-in copy or the copy was missing. [Exporter documentation](../../scripts/Export-GitHubWorkflowMap.md)

The `diagrams` job prepares the pinned PowerShell host with `./.github/actions/setup-powershell` right after checkout, before any repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require.

## Validation and limits

A missing or stale tracked map fails the job, with the command that regenerates it. The job writes the map in its own checkout only: it never commits, and its permissions are `contents: read`.

The path filters are asserted by `test/scripts/integration/workflows/ScriptsDocsCheck.Tests.ps1`, which also checks that the tracked map links to no file outside the filtered trees: a new kind of link must come with its filter. A path filter cannot tell an added or removed file from an edited one, so the filter is wider than the exact inputs: an edit to a script that no step runs, or to the text of a doc, starts a run that regenerates the same map.

The comparison proves that the tracked map matches the workflows of the checkout. It proves nothing about the receipts, the per-workflow graphs or the index, which the `GitHubWorkflowDocs` check of the registry covers.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
