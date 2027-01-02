# Invoke-DevWorkflow.ps1

<!-- script-source:begin -->
Source file: [`Invoke-DevWorkflow.ps1`](../../scripts/Invoke-DevWorkflow.ps1)
<!-- script-source:end -->

## Purpose and usage

The entry point of the Quietly development flow. The flow itself is a description held by the [DevWorkflow module](../../src/DevWorkflow/src/Quietly.DevWorkflow/README.md): which tasks a branch kind goes through, in which order, and which of them need a person's authorization. This script loads the checkout's own build through [Invoke-Quiet](Invoke-Quiet.md), observes the repository and either prints where the flow stands or runs one task.

```powershell
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1                                       # at a keyboard: the board; otherwise the status
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 status                                # status of the current branch
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 commit                                # at a keyboard: shows the pending paths, asks the message
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 -Console Spectre                      # the board with arrow-key menus and a live panel
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 next -WhatIf                          # what the next task would run
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 next                                  # run the first task that is ready as is
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 commit 'Message=Read duplicate keys'  # a task and its parameters
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 push -Authorize Push                  # a task a person authorized
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 start Kind=feature Name=panel -Authorize SwitchBranch
```

| Option | Behavior |
| --- | --- |
| `Task` | `status` (default, unless the board opens), `next`, or a task of the flow: `start`, `prepare`, `check`, `commit`, `plan`, `push`, `open`, `watch`, `merge`, `finish`, `release`, `tag`. |
| `Argument` | The words after the task: its parameters as `Name=Value`. The value is everything after the first `=`. Repeat a name to give a list: `Module=Quietly Module=Quietly.Git`. |
| `Workspace` | Where `start` works: `checkout` or `worktree`. Defaults to what the flow says for the kind of branch. |
| `Authorize` | The action a person authorized for this call: `SwitchBranch`, `Push`, `OpenPullRequest`, `FollowCi`, `Merge`, `DeleteWorktree`, `Release` or `Tag`. |
| `Typed` | For `merge`, `release` and `tag`: the pull request number or the version, in full. |
| `WorkspaceRoot` | Checkout or worktree to work in. Defaults to the checkout that holds the script. |
| `Console` | `Auto` (default), `Host`, `Spectre` or `Plain`. `Auto` is `Host` when the input and the output are a terminal, and `Plain` otherwise. `Spectre` is never chosen by `Auto`. |
| `AsObject` | Returns the result object instead of printing lines, and leaves the verdict to the caller. |

Status output:

```text
Quietly flow on branch fix/dotenv at 29ee73ac, main checkout
tree: 1 untracked; 0 ahead, 0 behind
route: kind fix,chore,doc, line work
  start    needs authorization SwitchBranch: Start a work branch from the fetched delivery branch.
  prepare  ready               Restore resources, test tools and binaries.
  commit   ready               Commit the checkpoint, after its checks.
  open     unknown             not observed: PullRequest
next: prepare
not observed: PullRequest, Checks, RunId, Modules, NextVersion
build: Quietly 0.2.0 (Checkout)
```

Task output, here a failure:

```text
task prepare: failed
  1 succeeded Initialize-Workspace.ps1 -Restore
  2 failed    Initialize-TestTools.ps1
      outcome: Failed
      | <last lines that the step wrote>
      log: <repository>/.tmp/dev/<time>-prepare-<id>/02-Initialize-TestTools.ps1.log
  3 not run   Build-Workspace.ps1
```

At a keyboard (the `Host` console):

- A named task shows its views, asks each parameter that it declares with `Ask` and that the command line did not give, then asks for its authorization when `-Authorize` did not give it. A choice is answered by its number or its name; an empty line takes the default, or skips an optional question.
- Yes authorizes, for that task, once. Anything else declines: nothing runs, and the call ends with `DevWorkflowTaskDeclined`. `merge`, `release` and `tag` are authorized by typing their target in full.
- Without a task the board opens: the status, `What next?` with the tasks that can be named, the result of the one chosen, again, until `quit`. The board reports each task itself and ends with exit code 0.

`-Console Spectre` asks the same questions with menus moved by the arrow keys, and draws the steps of a task while they run: their state, their time, and the last lines they wrote. It uses the Spectre.Console assembly of the checkout's build and needs a terminal: on a redirected stream it ends with `WorkflowConsoleUnavailable`.

A redirected stream, a script or an agent gets the `Plain` console: nothing is asked, and what is missing is refused as before. `-Console Host` reads its answers from a redirected input, one line per question.

Rules of a run:

- `next` never chooses a task that needs an authorization, nor one whose condition could not be judged.
- A task runs only on the line of its branch and when its condition holds; the refusal names the reason.
- A task that needs an authorization is refused without `-Authorize` and its exact action; `merge`, `release` and `tag` also without `-Typed` and their exact target. The script asks nobody: whoever calls it passes what a person decided.
- With `-WhatIf` nothing starts and neither is needed. The steps are printed as `planned`, with the authorization and the target that a real run would need.
- A step that fails stops the task. The script prints the end of what the step wrote and its log, then ends with `DevWorkflowTaskFailed` and a non-zero exit code. A declined `-Confirm` prints the plan, as `-WhatIf` does.

## Dependencies and side effects

Delegates the words and the verdict to [DevWorkflow.psm1](lib/DevWorkflow.md), the bootstrap to [Invoke-Quiet](Invoke-Quiet.md) with the companions `Git`, `Workflow` and `DevWorkflow`, and everything else to `Invoke-QuietDevWorkflow` of the module. It needs the built engine of the checkout and `git`.

- **Status** reads the repository through git queries that write nothing, the index file included, and uses no network.
- **A task** runs the scripts that the description names, from the `scripts/` of the repository it works in, one fresh `pwsh` per step through `quiet`, and `git` for `start` in a worktree and for `finish`. Its effects are those of these scripts. `merge` and `finish` run in the main checkout, on the facts of the worktree observed.
- Each step logs under `.tmp/dev/` of the repository where it runs.
- The preview is decided once, by `ShouldProcess`, and then passed on as an argument: the script sets its own `$WhatIfPreference` to `$false` so that the bootstrap and the read-only queries still run under `-WhatIf`.

## Critical review and verdict

- **The default console is the plain one.** `Host` is numbered choices and typed lines, and prints the result of a task when it ends, not while it runs. It is the default because it was run end to end in a real process.
- **`Spectre` is opt-in, and not yet seen in a terminal.** Its questions and its live panel are proven on a captured console, fed with keys from a queue. How it looks and behaves in a real terminal is still to be checked by a person; until then `Auto` does not choose it.
- **The board decides nothing.** It offers what the status allows and runs one task per choice. `Auto` opens it only when both streams are a terminal, so a script that forgets to name a task gets the status, never a question.
- **Five facts are not observed.** `PullRequest`, `Checks`, `RunId`, `Modules` and `NextVersion` need the network or the release tooling. `open` and `watch` are reported `unknown` and can be named explicitly; `merge` is refused, because its steps read the pull request.
- **`-Authorize` is a statement, not a proof.** The script cannot know that a person authorized the action; it only refuses to run without the statement. [Conduct](../../.agents/conduct.md) still decides what an agent may state.
- **Values are text.** A `Name=Value` word gives text, or a list of text. The script that receives it converts it.
- **A word cannot be written `-Name value`.** PowerShell would bind it to this script. The `Name=Value` form also survives `pwsh -File`, which passes no list and no table.

Tests: `test/scripts/integration/entrypoints/Invoke-DevWorkflow.Tests.ps1` runs the script in a child process on a fixture repository whose scripts are recording stand-ins: status and proof that it writes nothing, the `-WhatIf` preview, a task and its log, values passed intact, the failure of a step, the authorization, `-AsObject`, the `Host` console fed with typed lines (a question answered, an authorization given and declined, the board), and the refusal of `Spectre` on a redirected stream. The words and the verdict are covered by `test/scripts/unit/lib/DevWorkflow.Tests.ps1`; the flow, by the `Workflow` and `DevWorkflow` suites.

Verdict: fit for running the flow from a command line, an agent or a keyboard; the `Spectre` console awaits a look in a real terminal before it becomes the default.

<!-- script-contract:begin -->
## Execution contract

Purpose: Shows where the Quietly development flow stands on the current branch, or runs one of its tasks.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
