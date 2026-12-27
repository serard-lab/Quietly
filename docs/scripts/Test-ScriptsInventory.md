# Test-ScriptsInventory.ps1

<!-- script-source:begin -->
Source file: [`Test-ScriptsInventory.ps1`](../../scripts/Test-ScriptsInventory.ps1)
<!-- script-source:end -->

## Purpose and usage

Blocking ratchet over the script test platform. Every function exported by a `scripts/lib/*.psm1` module must be named by at least one `test/scripts/**/*.Tests.ps1` file. The exceptions are the legacy exports listed in `test/scripts/coverage.inventory.json`, and that list can only shrink. The check is registered as `ScriptsInventory` in [Invoke-WorkspaceChecks](Invoke-WorkspaceChecks.md), so it runs in Commit-Workspace and in the `source-checks` job of `companions-ci.yml`. `test/scripts/unit/quality/Inventory.Tests.ps1` asserts the same rule inside [Invoke-ScriptsTests](Invoke-ScriptsTests.md). A workspace without `test/scripts/` and without `src/` (an isolated commit fixture) is not applicable: the check returns `{Check, Applicable=$false}` and reads nothing else. A workspace with `src/` must ship `test/scripts/`, otherwise the check fails with `ScriptsTestsRootMissing: test/scripts`, so deleting the test tree never turns it off.

```powershell
./scripts/Test-ScriptsInventory.ps1                   # fail on a new untested export or a stale entry
./scripts/Test-ScriptsInventory.ps1 -UpdateBaseline   # after testing a legacy export: prune it from the list
./scripts/Invoke-WorkspaceChecks.ps1 -Check ScriptsInventory
```

| Options | Behavior |
| --- | --- |
| `WorkspaceRoot` | Workspace whose `scripts/lib`, `test/scripts` and inventory are read. Defaults to the parent of this scripts directory. |
| `UpdateBaseline` | Rewrites the inventory without its stale entries (exports now tested, or no longer exported). It never adds an entry, so a new untested export still fails. |

`coverage.inventory.json` holds `{"SchemaVersion": 1, "Untested": [...]}`. Each key has the form `lib/<File>.psm1::<Function>`. The keys are sorted and unique, and any other shape is rejected.

```mermaid
flowchart LR
    E[Test-ScriptsInventory.ps1] --> B[Read coverage.inventory.json]
    E --> X[Parse each scripts/lib/*.psm1: its single literal Export-ModuleMember -Function list]
    X --> R[Parse each test/scripts/**/*.Tests.ps1 once: the names it holds as string constants]
    B --> C{Compare}
    R --> C
    C -- untested and not listed --> F[Fail: ScriptsInventoryUntested]
    C -- listed but tested or gone --> S[Fail: ScriptsInventoryStale, or prune with -UpdateBaseline]
    C -- equal --> OK[Success]
```

## Dependencies and side effects

Delegates to [Test-ScriptsInventory.psm1](lib/Test-ScriptsInventory.md), which uses [ScriptsInventory.psm1](lib/ScriptsInventory.md) and [WorkspaceJson.psm1](lib/WorkspaceJson.md).

The check reads files and starts no process. The only write happens with `-UpdateBaseline` when entries are stale: the inventory is rewritten atomically. `-WhatIf` returns before any read. Nothing is staged, committed or published.

## Critical review and verdict

- **What "tested" means.** An export counts as tested when a test file holds its name, case ignored, as a whole string constant of its parsed source: a command, a bare argument such as `Mock Get-Foo`, or a quoted string such as `-CommandName 'Get-Foo'`, at any depth. A comment, an `It` title or a longer word does not count. This is a cheap, deterministic proxy. It does not prove that the test asserts anything about the export. That proof comes from line coverage (`coverage.targets.psd1`) and mutation (`psmutant.config.json`). The quality test also requires that no library listed as a coverage target keeps an inventory entry.
- **Dynamic dispatch.** A function called only through a computed name (for example `& ('Get-Quiet'+$name)`) is not seen. Its test must name it explicitly.
- **Effect wrappers.** Worker and orchestration functions (`Invoke-QuietScript*`, `*Worker`) that are exercised end to end by integration tests through their entry point stay in the legacy list until a test names them.
- **Strict exports.** A library whose Export-ModuleMember is missing, duplicated, uses a variable or a wildcard, or does not parse fails with `ScriptsInventoryExportsInvalid: <lib>`. The inventory therefore never silently skips a module.

Tests: `test/scripts/unit/lib/ScriptsInventory.Tests.ps1` covers:
- export discovery properties and rejection cases;
- fuzzed modules;
- whole-word reference matching, checked against an independent token oracle;
- baseline round-trip, rejection and fuzzing;
- the comparison property, which never grows the list.

`test/scripts/unit/lib/Test-ScriptsInventory.Tests.ps1` covers:
- pass, new, stale and prune;
- never adding an entry;
- no write when nothing is stale;
- a missing baseline;
- the not-applicable flat fixture and the fail-closed grouped workspace.

`test/scripts/unit/quality/Inventory.Tests.ps1` runs the rule on the repository.

<!-- script-contract:begin -->
## Execution contract

Purpose: Blocking ratchet: every export of scripts/lib must be referenced by a script test, except the shrink-only legacy list in test/scripts/coverage.inventory.json.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
