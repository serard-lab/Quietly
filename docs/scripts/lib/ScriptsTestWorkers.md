# ScriptsTestWorkers.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsTestWorkers.psm1`](../../../scripts/lib/ScriptsTestWorkers.psm1)
<!-- script-source:end -->

## Purpose and usage

The worker processes of a script test run of [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md). Each exported worker takes `-RequestPath`, the `request.json` its starter wrote, and is started by name in a `pwsh` of its own through [ScriptsWorker.psm1](ScriptsWorker.md). Import defines the commands without running anything.

| Function | Started by | Role |
| --- | --- | --- |
| `Invoke-QuietScriptsParallelTestWorker` | the launcher of [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md), supervised | plans the work items, runs them and merges their results |
| `Invoke-QuietScriptsTestWorker` | the parallel worker, once per work item, directly or through the Quietly launcher of [ScriptsTestEngine.psm1](ScriptsTestEngine.md) | one Pester run over its files |
| `Invoke-QuietScriptsTestCountWorker` | the parallel worker, once | discovery of the whole run, for the exact expected total |
| `Measure-QuietScriptsTestCount` | the two workers above, in their process | discovery-only test count |

The single-process worker, `Invoke-QuietScriptsTestWorker`, performs these steps:
1. Writes the `Running` status.
2. Sets `TEMP`, `TMP` and `TMPDIR` to the run's `tmp` directory (private `Set-QuietScriptsTestTemporaryDirectory`), then `QUIETLY_TEST_SEED`, `QUIETLY_SCRIPTS_ROOT` and `QUIETLY_WORKSPACE_ROOT`.
3. Imports Pester globally from its pinned path and requires exactly one loaded instance, version 6.3.0 (`ScriptsTestPesterVersionMismatch` otherwise). When the configuration enables the test result, Pester's own export is turned off and the worker writes the JUnit report itself once its texts are XML-safe; a disabled test result writes no report at all.
4. Runs one `Invoke-Pester` from an empty dynamic module, not from this module. A work item of a parallel run (`Announce` in its request) first prints `Tests expected: <n>`: `Measure-QuietScriptsTestCount` runs Pester's discovery alone (`Run.SkipRun`) from the same module, quietly and without coverage or result file, and counts the tests whose filters select them, a skipped one included.
5. Saves `report.json`, the terminal `status.json` and `summary.json`, and prints the failure details through `Write-QuietScriptsTestFailures` of [ScriptsTestFailures.psm1](ScriptsTestFailures.md).

The parallel worker, `Invoke-QuietScriptsParallelTestWorker`, runs every run, even one with a single worker, so every run gets the live test lines, the counts and the discovered total:
- **Plan.** It sets the same temporary directory, which every item's worker inherits, and plans the work items with [ScriptsTestShards.psm1](ScriptsTestShards.md) from the newest `durations.json` beside the run. Under `-Coverage` it plans one process per group of files, merges the commands the groups executed and applies the threshold to the whole.
- **Item worker.** Without an engine, each item is `Invoke-QuietScriptsTestWorker` of this library. When the request names an `EngineManifest`, each item is `Invoke-QuietScriptsTestQuietLauncher` of [ScriptsTestEngine.psm1](ScriptsTestEngine.md), which runs that same worker through `Invoke-Quietly`.
- **Progress.** It prints one line per finished item, `[<n>/<items>] <state> <item>: <passed> ✓, <failed> ✗, <skipped> ∞ (<seconds> s)`. While the items run, it reads each item's `output.log` ([`Read-QuietScriptsTestLiveShard`](ScriptsTestShards.md)) and prints one line per test as it ends, `[<mark>][<group>][<block> > <test>] <duration>`, with the test's duration, the mark `✓` passed, `✗` failed, `∞` skipped or `?` inconclusive, where the group is `G1`, `G2`… for a coverage group, and the test file key (with its part) otherwise.
- **Status.** It keeps `status.json` current: `Passed` and `Failed` add the live results of the running items to the saved reports of the finished ones, `Expected` sums the announced counts, `ExpectedPartial` stays true until every item has announced its count, `Counters` gives the monitor's columns (`Passed`, `Failed`, `Skipped`, `Inconclusive` from every item's live results, since a saved report has no inconclusive count, and `Items` as `<finished>/<items>`), and `Case` reads `<run>/<expected>[+] test(s) run; <finished>/<items> work item(s) finished`. A finished item counts its saved report, which also counts failed blocks and containers.
- **Discovery.** Before the items start, it also starts `Invoke-QuietScriptsTestCountWorker` in its own process (`discovery.stdout.log`, `discovery.stderr.log`), on the processor the run leaves free: it discovers every planned file with the run's environment, configuration and Pester, and saves `expected.json` (`{Count}`). The worker prints `[info] Computing # tests...` when it starts the discovery. Once that file exists, it prints `[info] Found <n> tests (<seconds> s)`, the wall time since the discovery started, its process start included, and publishes this count as the exact expected total; until then, and for good when the discovery fails, the total adds up the items' own announcements and stays partial. A discovery still running when the items end is stopped with its process tree.
- **Results.** Finally it saves the merged `report.json`, `results.junit.xml`, `durations.json`, status and summary. When tests fail, it prints the name, file and message of each failure and writes them, with their stack traces, to `failures.log` in the run directory, through `Write-QuietScriptsTestFailures`.

An exception becomes a `Crash` status. A timeout or a missing summary is recorded by `Wait-WorkspaceWorker` as `Timeout` or `Crash`.

## Dependencies and side effects

Imports ScriptsTests, WorkspaceJson, ScriptsWorker, ScriptsTestShards and ScriptsTestFailures. It names [ScriptsTestEngine.psm1](ScriptsTestEngine.md) by path only, for the process of an item, and never imports it. The workers set the environment variables above in their own process, import Pester globally there, start the item and discovery processes, and write the run's files: `status.json`, `report.json`, `summary.json`, `results.junit.xml`, `durations.json`, `expected.json`, `failures.log`, the coverage commands and the logs of each item.

## Critical review and verdict

Pester runs the test files in its caller's session state. Called from this module, the trusted `ScriptsTests.psm1` imported here would shadow the copy the tests import from `QUIETLY_SCRIPTS_ROOT`, and every mutant of that library would survive. The empty dynamic module's command lookup falls through to the global scope, so the tests see what they import. Pester is imported globally so that `Describe` in that scope resolves to the pinned instance instead of autoloading another Pester from `PSModulePath`, which would start a second, nested run. The integration test of [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) asserts both points: the copy is resolved and exactly one Pester is loaded.

Four files of `test/scripts/unit/lib/` test the library. They share the fixtures of `test/scripts/support/ScriptsTestRunnerFixture.psm1`, and `psmutant.config.json` lists them in this order, the fastest first, because a mutant runs them in that order [until a test fails](../Invoke-ScriptsMutation.md#configuration):

| Test file | Tests | Child process |
| --- | --- | --- |
| [`ScriptsTestWorkers.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsTestWorkers.Tests.ps1) | the three workers in the test process, over doubles; `Set-QuietScriptsTestTemporaryDirectory`, `Measure-QuietScriptsTestCount` | no |
| [`ScriptsTestWorkers.Processes.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsTestWorkers.Processes.Tests.ps1) | the count and the worker with the real Pester, an unreadable request | one `pwsh` per test |
| [`ScriptsTestWorkers.ParallelProcess.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsTestWorkers.ParallelProcess.Tests.ps1) | the parallel worker end to end | a `pwsh` and its workers |
| [`ScriptsTestWorkers.ParallelCoverage.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsTestWorkers.ParallelCoverage.Tests.ps1) | the parallel worker measuring coverage | a `pwsh` and its workers |

A test that starts a process goes in one of the last three, never in the first file.

The in-process tests replace Pester, the shard runner and the report builders with doubles, and check what each worker asks of them and saves: the request it stops at when unreadable, the pinned Pester and a second loaded one, the JUnit export, the group commands and the coverage percentage, the announcement of a work item, the plan of the items and of the coverage groups, the item worker chosen with and without an engine, the live lines, the status counters, the exact total from the discovery, the merged parts of a split file and a failing shard runner. The process tests run the worker in its own `pwsh` with the pinned Pester for a green run, a failing run with structured failure details, a failed `BeforeAll` and `AfterAll`, a crash on a Pester version mismatch, a disabled test result (nothing written, even relative to the working directory) and a failure message holding control characters. The parallel worker runs in its own `pwsh` over four files with a recorded duration that splits one of them: a passing file in two parts, a failing file, a file whose worker dies and a file that reads the run status while the others finish. It checks the merged report and JUnit (both parts kept), durations, the order of the first item, the progress lines with parts and crashes, the live status, the temporary directory its workers see, that name and tag filters keep files whole, and that an unplannable run is recorded as a crash. The library is the `ScriptsTestWorkers` mutation target (Break 100).

<!-- script-contract:begin -->
## Execution contract

Purpose: Worker body: imports the pinned Pester, runs the planned files once and saves report, status and summary.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
