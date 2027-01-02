# DevWorkflow module

`Quietly.DevWorkflow` holds the Quietly development flow as an executable description, [`Quietly.workflow.ps1`](Quietly.workflow.ps1): the tasks of a work branch, their order, which branch kind is worked on in the checkout or in a worktree, and which task needs an authorization. It is loaded by [`Quietly.Workflow`](../../../Workflow/src/Quietly.Workflow/README.md).

It teaches Core no native tool and registers no handler. It requires `Quietly`, `Quietly.Git` and `Quietly.Workflow`.

## Status

| Part | State |
| --- | --- |
| the description, its dialect (`Git`, `Ref`), `Get-QuietDevWorkflow` | available |
| states and resolved steps for facts that the caller gives | available, through `Quietly.Workflow` |
| local facts read from the repository, `Get-QuietDevWorkflowStatus` | available, read-only |
| facts that need the network or the release tooling: `PullRequest`, `Checks`, `RunId`, `Modules`, `NextVersion` | not yet: reported as not observed |
| running a task, `next`, a preview with `-WhatIf`: `Invoke-QuietDevWorkflow` | available |
| the entry point of this repository, [`scripts/Invoke-DevWorkflow.ps1`](../../../../docs/scripts/Invoke-DevWorkflow.md) | available: parameters and authorizations come from its arguments |
| the console board (`Ask`, `Show`, live output) | not yet |

The scripts that the description names can still be run by hand: [development loop](../../../../.agents/how-to-develop.md).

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

## Status of a repository

```powershell
./scripts/Invoke-Quiet.ps1 -Companion Git, Workflow, DevWorkflow -Code {
    param($runtime)
    $status = Get-QuietDevWorkflowStatus -Runtime $runtime     # or -WorkspaceRoot <another checkout or worktree>
    Format-QuietDevWorkflowStatus -Status $status              # plain lines
    $status.State.Next                                         # the first task that can run as is
}
```

```text
Quietly flow on branch fix/dotenv at 29ee73ac, main checkout
tree: 1 untracked; 0 ahead, 0 behind
route: kind fix,chore,doc, line work
  start    needs authorization SwitchBranch: Start a work branch from the fetched delivery branch.
  prepare  ready               Restore resources, test tools and binaries.
  ...
  open     unknown             not observed: PullRequest
next: prepare
not observed: PullRequest, Checks, RunId, Modules, NextVersion
build: Quietly 0.2.0 (Checkout)
```

The observation changes nothing and needs no network. It asks git, through the `quiet` of the runtime object, only these: `rev-parse` (repository paths, the fetched delivery branch), `--no-optional-locks status --porcelain=v2 --branch` (which leaves the index file alone), `tag --points-at HEAD` on a detached head, `merge-base` and `rev-list --count`. `Get-QuietDevWorkflowFact` returns the same facts without the flow: `Fact`, `Unobserved`, `Place`, `Pending`, `Upstream`, `WorkspaceRoot`.

| Fact | Observed as |
| --- | --- |
| `Branch`, `Kind`, `Name` | the branch, split at its first `/`; a branch without one has no kind; none on a detached head |
| `Detached`, `Tag` | a detached head, and a tag on it: a module tag (`*/v*`) first |
| `Head`, `Base` | the commit, and its merge base with `<remote>/<delivery>` |
| `Dirty`, `Conflicted` | something changed, unmerged or untracked; something unmerged |
| `Operation` | `merge`, `rebase`, `cherry-pick`, `revert` or `bisect` in progress in this worktree |
| `Ahead`, `Behind` | against the upstream of the branch, else against `<remote>/<delivery>` |
| `InWorktree`, `WorktreeRoot` | a linked worktree and its folder; the place is then `worktree`, else `main` |
| `Prepared` | the built engine and the test tool receipt are both present |

A fact that could not be observed is `$null` and is listed in `Unobserved`, so it is never read as false: a task whose condition reads it is `Unknown`. `Base`, and `Ahead` and `Behind` without an upstream, are unobserved until the delivery branch has been fetched, which the observation never does.

| Refusal | When |
| --- | --- |
| `DevWorkflowWorkspaceMissing` | no workspace is given or carried by the runtime, or it is not a directory |
| `DevWorkflowGitFailed` | a query failed, or answered something else than expected |
| `DevWorkflowGitTruncated` | a query wrote more than is kept: a partial answer is not an answer |
| `DevWorkflowStatusInvalid` | a status line of an unknown shape, so that a change of format is never read as a clean tree |

## Running a task

```powershell
./scripts/Invoke-Quiet.ps1 -Companion Git, Workflow, DevWorkflow -Code {
    param($runtime)
    $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task next -WhatIf          # preview: nothing starts
    $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task commit -Parameter @{ Message = 'Read duplicate keys' }
    $result = Invoke-QuietDevWorkflow -Runtime $runtime -Task push -Authorize Push
    Format-QuietDevWorkflowRun -Result $result                                      # plain lines
    $result.Run.State                                                               # Succeeded only when every step succeeded
}
```

- `status` observes and runs nothing. `next` runs the first task that is ready as is: a task that needs an authorization, or whose condition could not be judged, is never chosen that way.
- A named task must be on the line of the current branch and applicable. A task whose state is unknown can be named: it is the person's call, and it still stops if one of its steps reads a fact that was not observed.
- A task that needs an authorization runs only with `-Authorize <action>`; `merge`, `release` and `tag` also need `-Typed <target>` in full. Nothing here asks: the caller passes what a person decided. With `-WhatIf` neither is needed and nothing starts.
- `-Workspace checkout|worktree` chooses where `start` works; by default, what the `Ref` of the kind says.
- The steps run in the repository observed, with its own `scripts/`, one process each, through the `quiet` of the runtime. `merge` and `finish` are bound to the main checkout: observed from a worktree, they take their facts there and run in the main checkout.
- Each step logs to `.tmp/dev/<time>-<task>-<id>/<nn>-<target>.log` in the repository where it runs.

| Refusal | When |
| --- | --- |
| `DevWorkflowNothingNext` | `next`, and no task is ready as is |
| `DevWorkflowTaskNotOnLine` | the task is not on the line of this branch, or the branch has no line |
| `DevWorkflowTaskNotApplicable` | the condition of the task does not hold |
| `DevWorkflowTaskBlocked` | the task is bound to the main checkout and none was found (a bare repository) |
| `Workflow*` | what the engine refuses: a missing or unknown parameter, an unobserved fact, an authorization, a typed target |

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
