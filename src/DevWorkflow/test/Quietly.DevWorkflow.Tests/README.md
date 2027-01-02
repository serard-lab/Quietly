# DevWorkflow tests

Run the suite from the Quietly checkout with `./scripts/Invoke-WorkspaceCi.ps1 -Suite DevWorkflow`. It requires the local Core build.

| Cases | Technique |
| --- | --- |
| module loading from the selected checkout | example |
| the description is valid against the real `scripts/`: every `Run` target and parameter exists | example |
| tasks, lines and authorizations; nothing listed under "Ask first" runs unauthorized; the delivery and observe lines hold no editing task | examples and invariants |
| each kind of `Get-QuietWorkBranchKinds` reaches one line and one workspace; at most one route claims any situation | examples, then a property over 200 generated situations, fixed seed |
| every task resolves into the expected script and `git` calls for a sample branch; missing input is reported, not guessed | table of 17 resolutions |
| the real `New-CiImpactPlan.ps1` accepts the call of `plan` and refuses it without a destination | preview of the real script, `-WhatIf` |
| a git status reads into the branch, its head and what is pending; an unknown line is refused | tables, then a property over 200 generated statuses and as many damaged ones, fixed seed |
| facts from git answers: upstream or delivery counts, unfetched delivery branch, unrelated histories, first commit, tags, linked worktree, operations, `Prepared`; failed, incomplete and truncated queries are refused; only known read queries are asked | examples with a scripted git in place of `quiet` |
| status of a real repository: delivery branch, dirty and committed work branch, linked worktree, module tag, unknown kind, release branch, stopped merge | one fixture repository, cloned from a seed, through the session's `quiet` |
| tasks run end to end in a fixture repository: preview, `next`, a failing step, parameters, authorizations, typed targets, refusals; `start` and `finish` add and remove a real worktree, and a worktree with uncommitted work is kept | one fixture repository whose `scripts/` are recording stand-ins with the names and parameters of the real scripts |
| at a console: the views of `commit` and `push`, a question answered, a file offered, an authorization given and declined, a preview; the board runs the default task, reports a refusal, previews, and is bounded | the same fixture repository, answers from a list |
| a well-formed `Ref` becomes one route, a malformed one is refused with `DevWorkflowRefInvalid` | table, then a fuzz of 150 word sequences, fixed seed |

The cases write their descriptions under the run directory and change nothing in the repository. No mutation campaign covers this module yet.
