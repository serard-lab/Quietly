# DevWorkflow module

`Quietly.DevWorkflow` holds the Quietly development flow as an executable description, [`Quietly.workflow.ps1`](Quietly.workflow.ps1): the tasks of a work branch, their order, which branch kind is worked on in the checkout or in a worktree, and which task needs an authorization. It is loaded by [`Quietly.Workflow`](../../../Workflow/src/Quietly.Workflow/README.md).

It teaches Core no native tool and registers no handler. It requires `Quietly`, `Quietly.Git` and `Quietly.Workflow`.

## Status

| Part | State |
| --- | --- |
| the description, its dialect (`Git`, `Ref`), `Get-QuietDevWorkflow` | available |
| states and resolved steps for facts that the caller gives | available, through `Quietly.Workflow` |
| facts read from the repository, `status`, `next` | not yet |
| running a task, the console board, `scripts/Invoke-DevWorkflow.ps1` | not yet |

Until then the flow is run by hand with the scripts that the description names: [development loop](../../../../.agents/how-to-develop.md).

## Use

```powershell
./scripts/Invoke-Quiet.ps1 -Companion Git, Workflow, DevWorkflow -Code {
    $flow = Get-QuietDevWorkflow
    $flow.Lines['work']                                  # start, prepare, check, commit, plan, push, open, watch, merge, finish
    $flow.Tasks.Values | Where-Object Authorize | ForEach-Object { $_.Name + ': ' + $_.Authorize }
}
```

`Get-QuietDevWorkflowFlowData -Flow $flow` returns what the blocks read as `$Flow.Kinds` and `$Flow.Workspaces`, derived from the `Ref` declarations: pass it as `-FlowData` to `Get-QuietWorkflowState` and `Resolve-QuietWorkflowTask`. `start` defaults its workspace from the kind being started, not from the current branch.

`Get-QuietDevWorkflowDefinition` returns what the flow declares to the engine, ready to splat onto `Test-QuietWorkflow`. In a checkout it names `scripts/`, so every `Run` target and each parameter passed to it is checked against the real script.

## The flow

| Situation | Line | Worked on in |
| --- | --- | --- |
| `feature/*`, `companion/*` | `work` | a worktree |
| `fix/*`, `chore/*`, `doc/*` | `work` | the checkout |
| `release/*` | none: owned by `Invoke-QuietRelease.ps1` | |
| `develop` | `delivery`: `start`, `release`, `tag` | the checkout |
| a tag `<module>/v*` | `observe`: `check` | |

| Task | Authorization | Runs |
| --- | --- | --- |
| `start` | `SwitchBranch` | `Start-QuietWorkBranch.ps1`, or `git worktree add` from the fetched delivery branch |
| `prepare` | | `Initialize-Workspace.ps1 -Restore`, `Initialize-TestTools.ps1`, `Build-Workspace.ps1` |
| `check` | | `Invoke-WorkspaceChecks.ps1` |
| `commit` | | `Commit-Workspace.ps1` |
| `plan` | | `New-CiImpactPlan.ps1` |
| `push` | `Push` | `Push-Workspace.ps1` |
| `open` | `OpenPullRequest` | `New-PullRequest.ps1` |
| `watch` | `FollowCi` | `Watch-GitHubRun.ps1` |
| `merge` | `Merge`, typed | `Merge-PullRequest.ps1`, from the main checkout |
| `finish` | `DeleteWorktree` | `git worktree remove`, never forced, from the main checkout |
| `release` | `Release`, typed | `Invoke-QuietRelease.ps1` |
| `tag` | `Tag`, typed | `New-QuietPreviewTag.ps1` |

The authorizations are the actions that [conduct](../../../../.agents/conduct.md) lists under "Ask first". "Typed" means the person types the target in full: the pull request number or the version.

## The dialect

- `Git <arguments>` is `Exec git <arguments>`.
- `Ref <kind>[, <kind>]... | -Branch <name> | -Tag <pattern>`, then `-Line <line> [-Workspace checkout|worktree]` or `-OwnedBy <owner>`, is one route. Exactly one selector, and either a line or an owner; anything else is refused with `DevWorkflowRefInvalid`. Kinds, branches and tags compare case-sensitively.

## Tests

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite DevWorkflow
```

See the [test companion](../../test/Quietly.DevWorkflow.Tests/README.md).
