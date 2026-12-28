# Commit-Workspace.ps1

<!-- script-source:begin -->
Source file: [`Commit-Workspace.ps1`](../../scripts/Commit-Workspace.ps1)
<!-- script-source:end -->

## Purpose and usage

This entry point preserves its parameters and defaults and forwards explicitly bound parameters, including standard preview options, to [Commit-Workspace.psm1](lib/Commit-Workspace.md). See that library for the full operation, dependencies, examples, effects and validation limits.

## Dependencies and effects

Changes under `scripts/` or `.github/workflows/` trigger regeneration of the GitHub workflow Mermaid graphs, their index and the tracked workflow map before the default commit stages files. Review the matching workflow documentation and update its source SHA-256 receipt after a YAML change.

After a successful commit, the entry point writes a CI forecast to `artifacts/plan.md` in the selected checkout and prints its path. Use `-CiPlanPath` to choose another Markdown file. The default location is ignored by Git.

```powershell
./scripts/Commit-Workspace.ps1 -Message 'Update automation' -CiPlanPath .artifacts/review.md
```

Use `-Watch` to push the new commit to the open PR for the current work branch and start its CI monitor. `-MergePullRequest` implies `-Watch` and squash-merges after the selected run and required CI succeed on a head with linear history based on the current remote `develop`. The source branch is deleted by default. Pass `-NoBranchDelete` to preserve it.

```powershell
./scripts/Commit-Workspace.ps1 -Message 'Update automation' -Watch
./scripts/Commit-Workspace.ps1 -Message 'Update automation' -MergePullRequest
```

`-WhatIf` previews the commit: the checks that only read and both warnings run, nothing is staged, nothing is committed, and the exit code is 0 when they pass.

```powershell
pwsh -NoProfile -File scripts/Commit-Workspace.ps1 -Message 'Update automation' -WhatIf
```

- A check that holds its work back under `-WhatIf` is reported as `Preview`, never as `Success`: the preview does not prove it. Which checks do, and why: [the registry](Invoke-WorkspaceChecks.md#states-under--whatif).
- Started with `pwsh -File`, the entry point runs in the global scope, so its `-WhatIf` and `-Confirm` become the preferences that every library and every imported module reads. The file warning binds the product's `quiet` command outside them: see [fresh-session product loading](lib/Commit-Workspace.md#fresh-session-product-loading).

Imports its local library using `-DisableNameChecking -ErrorAction Stop` and invokes `Invoke-QuietScriptCommitWorkspace`. The library retains the original operation guards and output contract. Import alone does not run the operation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Commits the monorepo once and optionally pushes and follows its existing pull request.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
