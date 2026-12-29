# Script tests (`test/scripts`)

Pester 6 tests for the automation in [`scripts/`](../../scripts). Run them with [`Invoke-ScriptsTests.ps1`](../../docs/scripts/Invoke-ScriptsTests.md), never with a global `Invoke-Pester`: the runner imports the pinned Pester 6.3.0, and Windows PowerShell also ships Pester 3.4.0.

```powershell
./scripts/Initialize-TestTools.ps1                  # pinned Pester, PSScriptAnalyzer and PSMutant into .cache/test-tools
./scripts/Invoke-ScriptsTests.ps1                   # unit + integration, visible monitor
./scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Path unit/lib/CiImpact.Tests.ps1 -Seed 61207
./scripts/Invoke-ScriptsTests.ps1 -ThrottleLimit 6    # at most 6 worker processes
./scripts/Invoke-ScriptsTests.ps1 -Coverage -ThrottleLimit 1 -TimeoutSeconds 5400   # every file in one process: finds a file that leaks state into a later one
```

Without `-Coverage`, a run starts one `pwsh` worker per test file, up to one per logical processor but two by default (`-ThrottleLimit`, or `scriptsTests.throttleLimit` of `.container.local.yaml` for one machine). The longest files start first. A file that took longer than its share in earlier runs is split into parts by its `It` blocks, and the parts run in parallel. Each file therefore runs in a fresh process: a test must not rely on another file having run before it. A `-Coverage` run starts one worker per group of files instead, and merges the commands each group executed. Every worker uses `<run>/tmp` as its temporary directory. On Windows the runner adds a Defender exclusion for that directory for the duration of the run and removes it afterwards, also on failure. An elevated guardian outside the run's process tree holds the exclusion: an elevated session starts it directly, and an unelevated run asks once through the Windows elevation prompt only when given `-AllowElevationPrompt`; any other unelevated run never asks for elevation and goes without the exclusion. `-NoDefenderExclusion` skips this. [Invoke-ScriptsMutation](../../docs/scripts/Invoke-ScriptsMutation.md) does the same for its campaign's `<run>/tmp`, which also holds the slot copies, and deletes it at the end.

## Layout

| Path | Content |
| --- | --- |
| `unit/` | Pure tests of `scripts/lib/*.psm1` exports: no process, no network, writes only to `$TestDrive`, doubles through `Mock -ModuleName`. `unit/lib/<Library>.Tests.ps1` mirrors `scripts/lib/<Library>.psm1`. A library with slow tests has several files, `<Library>.<Part>.Tests.ps1`, the ones that start a child process apart: [why](../../docs/scripts/Invoke-ScriptsMutation.md#configuration). `unit/support` tests the test helpers themselves. |
| `unit/quality/` | Repository-wide rules run as tests, such as the export inventory ratchet (`Inventory.Tests.ps1`) and LF line endings (`LineEndings.Tests.ps1`). |
| `integration/` | Real entry points run in a child `pwsh` (`Invoke-QuietTestScript`) against fixture workspaces in `$TestDrive`, plus workflow contracts. |
| `support/` | Shared helpers, no business logic: `TestWorkspace` (paths, library import, fixture files, child processes and entry points), `Generators` (seeded generators), `Property` (property runner), `CiFixtures` (fixture catalogues and plans for the CI libraries), `CommitWorkspaceFixture` (a Git repository that passes every commit check, and a child run of Commit-Workspace), `ScriptsTestRunnerFixture` (a fixture workspace for the test runner, and its workers run in the test process or in a child). |
| `coverage.targets.psd1` | Libraries measured by `-Coverage`, with the minimum line coverage `Threshold` (raise it, never lower it). Outside Windows, lines marked [Windows-only](../../docs/scripts/lib/ScriptsTests.md#windows-only-lines) are left out. |
| `psmutant.config.json` | PSMutant configuration of [Invoke-ScriptsMutation.ps1](../../docs/scripts/Invoke-ScriptsMutation.md): the modules (`mutate`), their unit tests, the 14 operators, the 100 % break, declared equivalents with their proofs, and the repository keys `_minutes`, `_inputs` and `_windows`. |
| `coverage.inventory.json` | Shrink-only list of legacy `scripts/lib` exports that no test names yet. The blocking [ScriptsInventory check](../../docs/scripts/Test-ScriptsInventory.md) fails on any new untested export. After you add a test, run `./scripts/Test-ScriptsInventory.ps1 -UpdateBaseline` to prune the entry. |
| `ScriptAnalyzerSettings.psd1`, `analyzer/`, `ScriptAnalyzer.baseline.json` | Settings, repository rules and shrink-only baseline of the blocking [ScriptAnalyzer check](../../docs/scripts/Test-ScriptAnalysis.md). |

## Writing a test

- **Rule for code placement.** When the logic lives in a library, test the library and its exported functions. Entry points only orchestrate (RAC-PS-003), so they get an integration test, not a unit test.
- **Imports.** Import libraries through `Import-QuietTestLibrary -Name <Library>`. It reads `QUIETLY_SCRIPTS_ROOT`, which the runner sets and which mutation testing points to a mutated copy. Never import `scripts/lib` through a hard-coded relative path. It also removes any other copy of the library that an earlier test file left in the scope they share, whatever its path: a checkout script that a test runs from a copy of the workspace, such as the Git contract script in `GitCiImagePlan.Tests.ps1`, imports its libraries from that copy. A script that a test runs in the test process imports its own libraries into that scope too, and one of them may re-export functions of the library from its own copy, as `Common` does for `Ci.Process`: it then imports those functions of the library into that scope as well, so the library comes first. It throws `QuietTestLibraryShadowed` if a function of the library still resolves elsewhere: doubles would miss that copy, and the tests could reach the real host. A function that the test file defines itself stays first. When the scripts under test are a copy, as in a PSMutant sandbox, it also unloads the workspace's own copy of the library, which a checkout script that a test runs may have imported: Pester refuses to bind a double by module name to two copies. To run code inside the library, keep the module that it returns: `Get-Module` may still list a copy that another test file imported.
- **Completion.** Test an argument completer with `Get-QuietTestCompletion -Line <command line> -Directory $TestDrive`, which completes in a child `pwsh`. `TabExpansion2` in the test process imports the completer's library into the scope that the test files of a worker share, where it shadows the library of every later file.
- **File shape.** A `*.Tests.ps1` file holds only `BeforeAll`, `BeforeDiscovery`, `Describe` and `AfterAll` blocks at top level. The ScriptShouldProcess check classifies such a file as a test container. Any other top-level statement makes the file an executable script that needs ShouldProcess.
- **Errors.** Assert typed error codes (`Should -Throw -ExpectedMessage 'CiImpactPathInvalid*'`), not localized messages.
- **Child timeouts.** When a child exceeds its limit, `Invoke-QuietTestScript` returns its process tree in `Processes`, read before the tree is killed. `Invoke-QuietTestEntryPoint` puts that tree and the last output in its error, so the report names the process that was stuck.
- **Non-terminating errors.** Use `Use-QuietTestNonTerminatingError -Module $library -Command Get-Item -Action { ... }` to check that a direct caller stops on `QuietTestNonTerminatingError`. Choose a command without a mock alias. The helper restores the module after the action.
- **HTTP fixtures.** `Start-QuietTestHttpResponder -Body $bytes -ContentLength $length` can announce a size different from the payload. Omit `-ContentLength` to send the actual size. Use an ordinal `OrderedDictionary` for `-Headers` to send two spellings of a header in a fixed order. Inspect request headers through `Received.ToArray()` and call `Stop-QuietTestHttpResponder` in a `finally` block.

## Property and fuzz tests

```powershell
$seed = Get-QuietTestSeed           # QUIETLY_TEST_SEED from the runner, 61207 when unset
Invoke-QuietProperty -Name 'order invariance' -Seed $seed -Count 200 `
    -Generator { param($random) <# build one case from $random only #> } `
    -Property  { param($case) <# return $false or throw on violation #> } `
    -Shrink    { param($case) <# smaller candidate cases #> }
```

- **Randomness.** Generators must draw only from the `[Random]` they receive, so a case is reproducible from its seed.
- **Failures.** A failure throws `PropertyFailed: <name> seed=<seed> case=<i> caseSeed=<n> shrinks=<k> counterexample=<json>`. Replay it with `-Seed <seed>`.
- **Fuzzing.** Fuzz with hostile inputs (`New-QuietFuzzPath`, malformed objects) and assert that only the library's typed errors can occur.

## Mutation testing

```powershell
./scripts/Invoke-ScriptsMutation.ps1                       # every module of psmutant.config.json, visible monitor
./scripts/Invoke-ScriptsMutation.ps1 -Target ScriptsTests  # one module
./scripts/Invoke-ScriptsMutation.ps1 -RefreshCache         # every mutant runs, the new report is cached
./scripts/Invoke-ScriptsMutation.ps1 -NoCache              # every mutant runs, the cache is untouched
```

[PSMutant](https://github.com/Fortigi/PSMutant) mutates each module listed in `psmutant.config.json`, one change at a time, with all 14 operators. It runs the module's unit tests against each mutant in a sandbox. Each module must score 100 % with no survivors. Add an assertion for each observable change. For an equivalent mutant, explain why the change cannot affect behavior. The configuration accepts `"<file>:<function>:<description>": "<proof>"` under `equivalents`. A stale declaration fails the campaign.

Mutation runs only unit tests. Lines those tests never reach are outside the mutation score. The coverage campaign measures them separately. Pester instruments no command on a `param()` line. Place a default or a range check that matters in the function body so the tests can detect a change.

A line that only Windows runs gets no mutant on Linux, so CI mutates the modules listed under `_windows` on both hosts. A test that simulates a platform must prove the same thing on every host: a mutant that it kills on Linux alone survives on Windows.

To keep a proof beside a line, place `# PSMutant-Equivalent: <original> -> <mutation>: <proof>` directly above it. The description must identify exactly one mutant there. Use only one form of declaration for each mutant. See the [inline example](../../docs/scripts/Invoke-ScriptsMutation.md#configuration).

### Incremental cache and `_inputs`

The previous report of each selection of modules is cached in `.cache/script-mutation`, which is local and never committed. PSMutant keys each module by its content, its tests and the scripts they run, and reuses the verdicts of a module whose key did not change. So a second campaign reruns only the mutants of modules whose inputs changed.

Two rules keep the cache sound:

- **Import by literal file name.** The impact selection follows quoted `<name>.psm1`/`<name>.ps1` literals and `Import-QuietTestLibrary <name>`. A library name built at run time is not seen.
- **Declare repository reads in `_inputs`.** A unit test that reads a file outside `scripts/` and `test/scripts/` (the companion catalogue, a lock file, a workflow) reads it from the repository: `Get-QuietTestWorkspaceRoot` returns it, since the sandbox holds only those two trees and `.wsl`. Never derive the repository root from `$PSScriptRoot`: in the sandbox it names the copy. PSMutant's key cannot see such a file, so the module must name it in its `_inputs` globs. An edit of a declared file then drops the cached report. Prefer a `$TestDrive` fixture when the test does not need the real file.

Over-inclusion only costs reuse, so a broad glob is safer than a missing one. Keep globs away from ignored build outputs such as `obj/`, which make the fingerprint unstable.

## In CI

[tooling-ci.yml](../../docs/ci/github/script-tooling-ci.md) runs these tests in one of two scopes.
- In the full scope (a tooling or shared change, or a manual `Tooling` or `all` dispatch), everything runs.
- In the `scripts` scope (only `scripts/` or `test/scripts/` changed), only the test files and targets that the change reaches run. [ScriptsImpact.psm1](../../docs/scripts/lib/ScriptsImpact.md) selects them.

The jobs are:
- `script-tests` runs on Windows and on Linux, with the pinned tools restored by the `cache-test-tools` action. It runs `Invoke-ScriptsTests.ps1 -Headless -Coverage` for every test, or `-Headless -Path <selected files>` for a selection, without coverage.
  By default the workflow uses the processors of the runner minus one; a local run, on the host or in a container, uses the processors minus two. The [script test checkboxes](../../docs/README-pull-request-ci.md#script-test-workers) of a pull request run every test with 1, 3, 5, 8 or 11 workers instead.
- `script-mutation` deals the selected modules of `psmutant.config.json` into up to sixteen batches balanced by `_minutes`, plus two batches on Windows for the modules of `_windows`, and runs one PSMutant campaign per batch. Each job downloads the newest report seed of its own batch, an artifact selected by [Select-MutationSeed](../../docs/scripts/Select-MutationSeed.md), and uploads its report afterwards, even after a failure. The PR cache refresh checkbox runs every mutant with `-RefreshCache`, and still uploads the new report.
- `script-mutation-complete` then requires every selected module exactly once per host it runs on, in a passing batch, through [Assert-ScriptMutationShards](../../docs/scripts/Assert-ScriptMutationShards.md) `-Target`.

The selection follows the literal references that [ScriptReferences.psm1](../../docs/scripts/lib/ScriptReferences.md) finds, plus two headers, each on a line of its own near the top of a test file:
- `#ScriptsImpact: AllScripts` selects the file for any script change. Use it for a test that reads every script without naming it, such as an inventory or an analyzer.
- `#ScriptsImpact: RequiresBuild` makes `script-tests` build Core and Git first. Use it for a test that drives the built `quiet` engine.

A change to the test runner, to a file outside `unit/` and `integration/`, to a data file or a deletion selects everything.

A new module needs no workflow edit: the matrix is the `script-selection` output.
