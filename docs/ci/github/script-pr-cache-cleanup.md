# pr-cache-cleanup.yml

<!-- workflow-source-sha256: D34178D7AAC58D09DD08C7DB26D3370FF920EB8EF4FBD902C346D27441716CC9 -->

## Purpose

Deletes the GitHub Actions caches of a pull request when it closes. A pull request saves its caches in its own scope, `refs/pull/<number>/merge`. Nothing reads that scope after the close, but its caches still count against the 10 GiB of the repository, and GitHub evicts the least recently used caches first, which can be those of `develop`.

It also deletes the script mutation seeds of the pull request runs: the artifacts `serard-lab-quietcli-script-mutation-seed-*` that the batches of [tooling-ci.yml](script-tooling-ci.md) upload for the next run of the branch. No other run trusts them once the pull request is closed.

## Triggers

`pull_request` with the `closed` type only: merged or not. There is no manual dispatch; run [Remove-PullRequestCaches.ps1](../../scripts/Remove-PullRequestCaches.md) by hand for any other pull request.

<!-- workflow-generated:begin -->

[Workflow source](../../../.github/workflows/pr-cache-cleanup.yml)

## Jobs and dependencies

Generated from the workflow by Sync-GitHubWorkflowsReadme.ps1. Conditions can skip jobs; edges express declared needs.

~~~mermaid
flowchart TD
    event["Triggers: pull_request"]
    job_cleanup["cleanup"]
    event --> job_cleanup
~~~

| Job | Execution | Needs | Condition | Script entry points |
| --- | --- | --- | --- | --- |
| cleanup | runner ubuntu-26.04 |  | <code>github.event.pull&#95;request.head.repo.full&#95;name == github.repository</code> | [`./scripts/Initialize-PowerShellHost.ps1`](../../scripts/Initialize-PowerShellHost.md), [`./scripts/Remove-PullRequestCaches.ps1`](../../scripts/Remove-PullRequestCaches.md) |

<!-- workflow-generated:end -->

## Scripts and effects

The `cleanup` job checks out the base branch, not the pull request, so the script that deletes is never one the pull request proposed. It then runs `Remove-PullRequestCaches.ps1 -HeadBranch <head branch> -RepositoryId <id> -Apply -Confirm:$false` for the closed pull request: the caches of its scope, then the seeds of the `pull_request` runs of its head branch whose head repository is this one. The job holds `contents: read` and `actions: write`; the GitHub CLI reads the run token from `GH_TOKEN`.

The job is skipped for a pull request from a fork: its token is read-only and cannot delete a cache. The job has no cache step of its own, because a cache it saved would land in the scope it has just emptied.

Right after checkout, the `cleanup` job prepares the pinned stable PowerShell host with `Initialize-PowerShellHost.ps1`, before any other repository script: the runner's preinstalled pwsh is older than the PowerShell 7.7 that the scripts require. It does not use `./.github/actions/setup-powershell`, whose host archive cache it would save in the scope it has just emptied, so it downloads the checksum-pinned archive each time.

## Validation and limits

- The script deletes only caches whose `ref` is exactly the scope of the pull request, and stops before the first deletion if the listing holds any other ref.
- A run of the pull request that is still saving caches or seeds at the close can add them after the cleanup. Caches stay until GitHub evicts them, seeds until their 30 days of retention end.
- A seed of a branch reused by a later pull request is deleted with the first one; the later pull request saves its own again.
- A base branch that does not hold the script yet fails the job; nothing is deleted. A base branch whose script predates `-HeadBranch` fails the same way until it is merged.
- Hosted execution is the only proof that the token may delete caches and artifacts: the local tests use a GitHub CLI double.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
