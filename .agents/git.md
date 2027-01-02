---
kind: facet
scopes: **
facets: git, ci
---
# Git: branch, commit, push, pull request

Commit suite boundaries: [commit-workspace](../docs/testing/commit-workspace.md). What is never done, bypassing a check included: [conduct](conduct.md).

```powershell
# 1. Only with explicit user approval, start a branch from the fetched develop.
pwsh -NoProfile -File scripts/Start-QuietWorkBranch.ps1 -Kind fix -Name dotenv-duplicates
# 2. Commit each validated, coherent checkpoint
pwsh -NoProfile -File scripts/Commit-Workspace.ps1 -Message 'Reject duplicate dotenv keys'
# 3. Read artifacts/plan.md; regenerate it only when missing or stale
pwsh -NoProfile -File scripts/New-CiImpactPlan.ps1
# 4. Push, only when explicitly authorized
pwsh -NoProfile -File scripts/Push-Workspace.ps1 -Branch fix/dotenv-duplicates -PrCommentBodyFile artifacts/pr-comment.md
# 5. Follow CI
pwsh -NoProfile -File scripts/Watch-GitHubRun.ps1 -RunId <run-id>
# 6. Merge, only when authorized
pwsh -NoProfile -File scripts/Merge-PullRequest.ps1 -PullRequest <number>
```

The same steps as tasks, per kind of branch: [development flow](../docs/README-dev-workflow.md). These rules stay the authority.

## Branch

- Follow [the branch approval rule](../AGENTS.md#always). On `develop`, wait for approval to switch to a work branch before editing.
- `Start-QuietWorkBranch.ps1` pulls `develop` and starts from it, never from the current branch and never tracking it. It carries pending work over through a retained stash.
- `release/*` version commits are reserved for `Invoke-QuietRelease.ps1`: see [release](release.md).
- Deliver through a pull request and the required GitHub CI, including for workflow and CI changes.

## Commit

- Commit from the monorepo root, at validated, coherent checkpoints, without waiting for a reminder. One commit per file is not required.
- Account explicitly for every created, modified or deleted file. Review the exact staged paths and diff. Never accumulate unrelated completed work.
- Cross-module changes belong together when splitting them would break dependency contracts, builds or tests. Keep unrelated module changes separate; order shared foundations before their consumers.
- The message describes the resulting behaviour and the relevant validation.
- Never include generated artifacts or another task's unfinished work.
- Preserve completed work in a commit before a new phase or any operation that could replace it.

| Switch | Effect |
| --- | --- |
| `-NoAll` | commits only the prepared index, with no `git add --all`; checks run on a temporary index snapshot; unstaged changes stay untouched; an empty index or an invalid staged project or policy blocks |
| `-WhatIf` | checks that only read still run, one reported as `Preview` did not; index and HEAD stay unchanged |
| `-CoAuthoredBy Claude` | adds a trailer, only to credit the agent that produced this commit; none by default. `Claude` resolves to `Claude Sonnet 5 <noreply@anthropic.com>`, `Codex` to `Codex <noreply@openai.com>`; a literal `Name <email>` is kept |
| `-No*Check`, `-SkipCheck` | reports an explicit omission, never a success |
| `-CiPlanPath` | selects where the CI plan is written |

- Before staging, `Commit-Workspace.ps1` validates discovered manifests and runs the shared check registry: see [scripts](scripts.md). Script and doc drift, and binary and size checks, are non-blocking warnings.
- After a successful commit, read the generated plan and give the user its link and selected scope. Before pushing, check that the plan matches the branch head.

## Push and comment (RAC-PR-001)

- After an explicitly authorized push of a `feature/*`, `fix/*`, `chore/*`, `companion/*` or `release/*` branch, add one PR comment summarizing the pushed checkpoint, the changes and the actual validation.
- Read the existing PR context first. Use GitHub CLI and a UTF-8 Markdown body file.
- `Push-Workspace.ps1` automates this for the selected GitHub remote and one existing open PR. Without `-PrCommentBodyFile` it lists the current PR commits without claiming qualification.
- Always pass `-Branch <work branch>`: the default, `main`, does not exist here.
- Open a pull request only on request, with `New-PullRequest.ps1 -Title <title> -BodyFile <file>`; `-PreviewBody` shows the description and creates nothing. Without a console, add `-Confirm:$false` once authorized.
- Never duplicate a checkpoint comment, edit another comment, or run the full companion suite merely to push.
- `-WhatIf` sends neither push nor comment. Report a comment failure separately from a completed push.

## Follow and merge

- Monitoring the CI of a pushed branch needs a request: see [conduct](conduct.md).
- `Commit-Workspace.ps1 -Watch`, when explicitly authorized, pushes the committed SHA to its existing PR and follows its run.
- `-MergePullRequest` adds the final squash merge, only after the same SHA passes `Quietly required CI` and its history is linear on the current remote `develop`.
- `Merge-PullRequest.ps1` performs a separate authorized merge. It deletes the source branch unless `-NoBranchDelete`.
