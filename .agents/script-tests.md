---
kind: scope
scopes: test/scripts/**, scripts/lib/**
facets: testing, qualification
---
# Tests of the repository scripts

Guide: [test/scripts/README.md](../test/scripts/README.md). Strategy: [testing](testing.md). What a script change selects, and how to qualify companions after it: [ci](ci.md).

## Run

```powershell
pwsh -NoProfile -File scripts/Initialize-TestTools.ps1 # pinned Pester, PSScriptAnalyzer and PSMutant
pwsh -File scripts/Invoke-ScriptsTests.ps1 # unit and integration, visible monitor
pwsh -File scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Path unit/lib/CiImpact.Tests.ps1 -Seed 61207
pwsh -Command "& ./scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Path 'unit/lib/CiImpact.Tests.ps1','unit/lib/EnvFile.Tests.ps1'" # several files, one run
pwsh -File scripts/Invoke-ScriptsMutation.ps1 -Target CiImpact # PSMutant on one module: CI runs it, the workstation only on request
pwsh -NoProfile -File scripts/Invoke-ContainerScriptsTests.ps1 -Coverage # Linux, in a disposable Alpine SDK container
```

- Tests are Pester `Describe`/`It` files, imported from the pinned `Initialize-TestTools.ps1` cache, never from a global module.
- Run them through `Invoke-ScriptsTests.ps1`. A filtered run is partial and never qualifies.
- `pwsh -File` binds `-Path a,b` as the single string `a,b`: pass several values through `pwsh -Command`, each one quoted, as above.
- `Invoke-ContainerScriptsTests.ps1` measures Linux results locally. It is Alpine (musl), not the hosted runner: report it apart from hosted results.

## Placement

| Directory | Subject | Means |
| --- | --- | --- |
| `unit/` | `scripts/lib` libraries and their exported functions | doubles and `TestDrive` only |
| `integration/` | real entry points in a child `pwsh`, workflow YAML contracts | fixture workspaces |
| `support/` | seeded property and fuzz helpers | replay with `-Seed` |

- Import a library with `Import-QuietTestLibrary -Name <Library>`, never through a relative path.
- Write the name of each `support/` module that the test loads in the test file, as `'Generators.psm1'` or `'Generators'`. A change of a script that the module names selects the test, and the mutation targets it judges, [through that name](../docs/scripts/lib/ScriptsImpact.md#support-modules).
- Test an argument completer with `Get-QuietTestCompletion`. Never call `TabExpansion2` in the test process.
- Test a preview with `Invoke-QuietTestScript` too. Only `pwsh -File` makes `-WhatIf` the preference of the global scope, which every library and imported module reads; `Invoke-QuietTestEntryPoint` calls the entry point and leaves it off.
- Test fixtures preserve the imported library graph. Module-bound doubles and mutations run in their owning module and restore adapters after use.
- Use `Use-QuietTestNonTerminatingError` on an unmocked direct dependency to test error preferences. Use `Start-QuietTestHttpResponder -ContentLength` to simulate a declared body size. See [test helpers](../test/scripts/README.md#writing-a-test).
- Assert typed error codes, not localized messages:

```powershell
{ Test-QuietScriptLayout -WorkspaceRoot $root } | Should -Throw -ExpectedMessage 'ScriptLayoutInvalid: *'
```

## Packaged distributions

`GalleryPackaging`, `WorkspacePackage` and `EngineDistributions` install and probe a package as a consumer would.

- No source tree, no Git, no neighbouring checkout: a nearby checkout never substitutes its binary receipt for the package's.
- A probe emits structured JSON on success and on failure, and keeps a nonzero exit for a rejection.
- A damaged binary is rejected with the exact `RecallToolsBinaryIntegrityFailed`; a decoder failure or an unrelated child error never counts.

## Impact headers

A header sits on a line of its own near the top of the test file.

| Header | Use it when the test |
| --- | --- |
| `#ScriptsImpact: AllScripts` | reads every script without naming it |
| `#ScriptsImpact: RequiresBuild` | drives the built engine; without one, a local container run skips its build |

## Ratchets

- Every new export is covered by a test, or explicitly baselined in `coverage.inventory.json`. That list may only shrink (`ScriptsInventory` check).
- A new or changed library is a module of `test/scripts/psmutant.config.json`, mutated by PSMutant with all 14 operators against its unit tests. Every module scores 100 % with no survivor (`thresholds.break`).
- A new module goes at the end of `mutate`. Declare `_minutes` only for a module measured at two minutes or more on GitHub, and list under `_windows` a module with Windows-only lines. How `tooling-ci.yml` batches the modules: the configuration linked below.
- PSMutant judges a default or a validation of `param()` only when the first statement of the body shares that line: [why](../docs/scripts/Invoke-ScriptsMutation.md#configuration). Write it so in a module you change.
- Kill a surviving mutant with a test. Prove a true equivalent once, under `equivalents` or with an [inline PSMutant-Equivalent comment](../docs/scripts/Invoke-ScriptsMutation.md#configuration). PSMutant rejects stale declarations.
- List the survivors a CI run counts from its downloaded batch artifacts, on a checkout of the tested revision: `scripts/Get-ScriptMutationSurvivors.ps1 -ReportRoot <dir>`.
- Mutation judges the unit and integration tests, it does not replace them: a module's `tests` are its unit tests only.
- A mutant runs the `tests` of its module in their order, until one fails. Keep the tests that start a child process in files of their own, listed last, as `Invoke-ScriptsTests.WorkerProcesses.Tests.ps1`: [why](../docs/scripts/Invoke-ScriptsMutation.md#configuration). Review checks it.
- `ScriptAnalyzer` blocks new PSScriptAnalyzer findings and stale baseline entries.

```json
"mutate": ["scripts/lib/Podman.psm1"],
"tests": { "scripts/lib/Podman.psm1": ["test/scripts/unit/lib/Podman.Tests.ps1"] },
"_inputs": { "scripts/lib/Podman.psm1": [".wsl/podman-machine-default.wsl.conf"] }
```
