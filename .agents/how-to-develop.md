---
kind: procedure
scopes: **
facets: testing, platforms, git, conduct
---
# Procedure: develop a change locally

Machine setup: [workstation](workstation.md). Branch, commit and push: [git](git.md). What needs permission: [conduct](conduct.md). Guide: [development](../docs/README-development.md).

## Steps

1. Prepare the checkout, once. A new clone or worktree starts without the ignored files: pinned resources, test tools, binaries. Run from its own root:

```powershell
pwsh -NoProfile -File scripts/Initialize-Workspace.ps1 -Restore # else the engine fails with DependencyIntegrityFailed
pwsh -NoProfile -File scripts/Initialize-TestTools.ps1 # else a container run fails with ContainerScriptsTestToolsMissing
pwsh -NoProfile -File scripts/Build-Workspace.ps1
```

   Without `-Restore`, `Initialize-Workspace.ps1` only verifies the monorepo structure.

2. Read the scope and facet files of every path you touch: the routes of [AGENTS.md](../AGENTS.md).
3. Make the change, with its tests and its docs.
4. Rebuild when binaries are missing or stale, then use a fresh process.
5. Run the tests that the change affects: see [testing](testing.md) and [script-tests](script-tests.md).

```powershell
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Git # visible monitor; -Suite All for every companion
pwsh -File scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Path unit/lib/CiImpact.Tests.ps1 -Location host
```

6. Run the gates that a commit runs:

```powershell
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1
```

7. Commit the checkpoint: see [git](git.md).

To see where the branch stands in these steps, or to run one of them as a task of the flow:

```powershell
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 # status: tasks of the branch, which one is next
pwsh -NoProfile -File scripts/Invoke-DevWorkflow.ps1 next -WhatIf # what the next task would run
```

`-Authorize` states a permission that a person gave; it never replaces one: see [conduct](conduct.md).
The tasks, lines and routes of the flow: [generated document](../docs/README-dev-workflow.md). After a change of the description, run `scripts/Sync-DevWorkflowDocs.ps1 -Apply`.

## Local runs

- Run one suite at a time on a workstation, every worktree included: `Exclusive` cases measure time and require no competing campaign. If another one runs, wait; never stop it.
- Pass an absolute `-RunDirectory` to `Invoke-WorkspaceCi.ps1`: a Core fixture rejects a relative root with `ControlledFixtureRequiresNewAbsoluteRoot`.
- Before pushing a new or changed file of `test/scripts/`, run it with `-Location host`, then with `-Location container`: a pass on Windows says nothing about Linux.
- A full companion campaign needs a request, and mutation stays in CI: see [testing](testing.md).

## In a worktree

- Do not bypass a missing preparation with `-Quietly off`: run step 1.
- Keep its root short, and pass a short `-RunDirectory` such as `<worktree>/.tmp/r1`: Git fixtures reach the [Windows path limit](platforms.md#long-paths).

## Done when

- The tests that the change affects pass.
- `Invoke-WorkspaceChecks.ps1` reports every check as `Success`.
- The report states what ran, on which host and revision, and what did not: see [reporting](reporting.md).
