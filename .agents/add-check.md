---
kind: procedure
scopes: scripts/Invoke-WorkspaceChecks.ps1, scripts/Test-*.ps1
facets: testing, ci, documentation
---
# Procedure: add a workspace check

A check is a blocking gate run by `Invoke-WorkspaceChecks.ps1`, by `Commit-Workspace.ps1` and by the `source-checks` job of `companions-ci.yml`. Registry rules: [scripts](scripts.md). Writing the script itself: [add-script](add-script.md).

## Steps

1. Write `scripts/Test-<Name>.ps1` and its library with [add-script](add-script.md). It returns a result object on success and throws one coded error that lists every violation.
2. Decide applicability. An isolated commit fixture has no `src/` and none of the check's inputs: return a not-applicable result. A real workspace must never turn the check off by deleting its input: fail with a coded error instead.
3. Run the check on the real tree. It passes, or the tree is fixed in the same change. Never register a red check.
4. Add the entry to the registry of `scripts/Invoke-WorkspaceChecks.ps1`, at its place in the order:

```powershell
@{Name='AgentInstructions';Script='Test-AgentInstructions.ps1';Arguments=@{WorkspaceRoot=$WorkspaceRoot}},
```

5. Add the name to every place that enumerates the registry:
   - `docs/README-automation-contracts.md`
   - `docs/scripts/Invoke-WorkspaceChecks.md`
   - `docs/scripts/lib/Commit-Workspace.md`
   - the `SkipCheck` list of the fixture in `test/scripts/integration/entrypoints/New-CiImpactPlan.Tests.ps1`
6. Add an integration test of the registry entry: `-Check <Name>` succeeds, fails on a defect, and `-SkipCheck <Name>` reports an explicit omission.
7. Change no workflow: `source-checks` runs the whole registry on every pull request and develop push, whatever changed.
8. Run the full registry and the test of step 6:

```powershell
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check <Name>
pwsh -File scripts/Invoke-ScriptsTests.ps1 -Kind Integration -Path integration/entrypoints/Test-<Name>.Tests.ps1
```

## Design of a good check

- Decidable from the tree: no network, no process, no clock.
- Read-only. A check that can repair has a separate `Sync-*.ps1 -Apply`.
- Returns its result whenever it inspected, under `-WhatIf` too: the registry reports a check without a result there as `Preview`.
- One error, every violation, stable order, with the file of each: see [errors](errors.md).
- Fast enough to run on every commit.

## Done when

- The full registry reports every check as `Success`, the new one included.
- A deliberate defect makes the new check fail with its coded error, and removing it makes the check pass.
- `-SkipCheck <Name>` is reported as an omission, never as a success.
