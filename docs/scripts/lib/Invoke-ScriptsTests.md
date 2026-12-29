# Invoke-ScriptsTests.psm1

<!-- script-source:begin -->
Source file: [`lib/Invoke-ScriptsTests.psm1`](../../../scripts/lib/Invoke-ScriptsTests.psm1)
<!-- script-source:end -->

Implements [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md). It exports `Split-QuietScriptsTestPath` (splits a comma-joined `-Path`, which `pwsh -File` passes as one string, into its paths; both the host and the container run use it), `Invoke-QuietScriptInvokeScriptsTests` (launcher), `Resolve-QuietScriptsTestLocation` (host or container), `Get-QuietScriptsTestSkippedSelection` (the tests a container skipped), `Invoke-QuietScriptsTestsInContainer` (a container run and its Windows complement), `Invoke-QuietScriptsTestWorker` (single-process worker body), `Measure-QuietScriptsTestCount` (discovery-only test count), `Invoke-QuietScriptsTestCountWorker` (discovery of a whole parallel run), `Resolve-QuietScriptsTestEngine` (the Core engine a run can dogfood), `Invoke-QuietScriptsTestQuietLauncher` (a work item run through `Invoke-Quietly`) and `Invoke-QuietScriptsParallelTestWorker` (parallel worker body). Import defines the commands without running anything.

The run dogfoods Quietly when it can. `Resolve-QuietScriptsTestEngine -WorkspaceRoot` returns `{Manifest, Reason}`: `Manifest` is this checkout's Core manifest when every output its `BuildProjects` declare passes `Test-QuietBuildManifest`. A missing, stale or modified build gives a null `Manifest` and the reason, and the run goes on without the engine. The launcher writes `EngineManifest` and `TimeoutSeconds` into `request.json` and prints `Runner: Invoke-Quietly (<manifest>)` or `Runner: direct processes (Quietly engine unavailable: <reason>)`. With an engine, the parallel worker starts each work item as `Invoke-QuietScriptsTestQuietLauncher -RequestPath` instead of the single-process worker. That launcher imports the engine and runs the single-process worker in a child `pwsh` through `Invoke-Quietly`, with the run's own time limit. Each standard output line of the child goes through `Add-QuietScriptsTestLiveLine` on a relay state (`New-QuietScriptsTestRelayState`): only the `Tests expected: <n>` announcement and one `[<mark>][<block> > <test>] <duration>` line per test reach the item's `output.log`. Standard error lines go to its standard error. When the engine cannot run the child, or its outcome is not `Success`, the reason goes to standard error, and to `status.json` when the child saved neither a report nor an error of its own.

`-Quietly auto|on|off` (from `scriptsTests.quietly` of [`.container.yaml`](ContainerConfiguration.md)) controls that choice. `auto` is as above. `on` throws `ScriptsTestQuietlyUnavailable: <reason>` before any effect when the engine is missing or stale. `off` never looks for the engine. The parameter takes these values in lowercase only, as the configuration does: PowerShell's default, case-insensitive `ValidateSet` let `-Quietly ON` through, and the run then fell back to `auto`, silently bypassing the engine requirement. The launcher declares no default for it: without a value it runs as `auto`, and a default there would be a literal that no test could tell from its absence. The defaults and the validations of the four functions whose `param()` holds one are judged by PSMutant, because the first statement of each body shares that line: see [Invoke-ScriptsMutation](../Invoke-ScriptsMutation.md#configuration).

When no `-Seed` is given, the run draws one from 1 to 2147483646. The default run directory ends with six random hexadecimal digits. Both come from `Get-QuietScriptsTestRandom`, which the tests replace to pin these bounds.

The run happens on the host or in a container:

- **Placement.** `Resolve-QuietScriptsTestLocation -Configuration -Location -WorkspaceRoot -Headless -HostOnly` decides where it runs and returns `{Engine, Image, Pull, Reason}`; its rules are in [ContainerConfiguration.md](ContainerConfiguration.md). For `auto`, it checks that the image is local with `image inspect`.
- **Container run.** `Invoke-QuietScriptsTestsInContainer` prints `Location: container (<engine>, <image>)` and runs the selection by path through `Invoke-QuietContainerScriptsTests`. The container restores the resources and builds the engine only when `-Quietly on` asks for it or a selected test declares `#ScriptsImpact: RequiresBuild` ([`Test-QuietScriptsTestsRequireBuild`](ScriptsImpact.md)). Otherwise it passes `-SkipBuild`, prints `Build: skipped, no selected test requires the engine`, and the guest starts its workers directly. The guest reads `scriptsTests.quietly` from the tracked `.container.yaml` only: a tracked `on` with a local `off` would make the guest fail without the engine. Paths are converted to `/`, and the deadline is capped at 6600 s. The guest runs with `-Location host` and the same `-ThrottleLimit`. The function then prints `Container: <state>, <n> passed, <n> failed, <n> skipped`, or `Container: <state> (<error>)` without a report.
- **Windows complement.** On Windows, `Get-QuietScriptsTestSkippedSelection` reads the tests the guest skipped from its `report.json` (`Cases`). Each gives its file relative to `test/scripts`, and its full name with wildcard characters escaped. `Invoke-QuietScriptInvokeScriptsTests` runs them on the host in `<run>/host`, with the guest's seed and without coverage, after `Host: <n> test(s) the container skipped run on this Windows host`.
- **Failure details.** The guest's launcher lists its failures (see step 7 below) with guest paths. When the copied guest run directory holds a `failures.log`, the host prints `Container failure details: <run>/guest/failures.log`.
- **Outcome.** The outcome adds `Location`, `Container` (the guest's counts) and `Host` (the host run, or null). It succeeds only when both runs do, and a container failure is reported first. The counts add up both runs.

## Purpose and usage

A coverage run deals one group of files per worker. With `-CoveragePlan`, which the automatic pull request runs pass, it deals at least eight groups when there are enough files, so that a later run measures again only the groups that a change reaches. The throttle still bounds concurrent processes. Only new measurements count towards the test totals. Each more group costs one more preparation of the coverage: [ScriptsTestShards.md](ScriptsTestShards.md) gives the measured cost of one and the estimate for eight.

The launcher performs these steps in order:
1. Validates the plan, the coverage targets and the monitor platform before any effect. The platform comes from the private adapter `Test-QuietScriptsTestsWindowsHost`, which tests replace to cover both platforms anywhere.
2. Prepares the pinned Pester through `Initialize-QuietTestTools`.
3. Creates a new run directory, by default `<report root>/scripts-tests/<UTC yyyyMMdd-HHmmss>-<6 random hex digits>`. A relative `-RunDirectory` is resolved against the PowerShell location, not the process directory: an editor terminal starts with a lower-case drive letter there, and `TestDrive`, which lives under the run directory, would then differ in case from every path a test resolves from its location.
4. Writes `request.json` (plan, seed, roots, pinned module path, Pester configuration, worker count from `-ThrottleLimit` and the run's `tmp` directory).
5. Unless `-NoDefenderExclusion` is set, on Windows, asks [Fix-WindowsDefender.psm1](Fix-WindowsDefender.md) to exclude `<run>/tmp` from Defender scanning; it removes that exclusion in a `finally` block once the worker ends. It passes `-AllowElevationPrompt` on only when the run was given it, so an unelevated run asks for elevation only when told to, with or without a monitor; `Invoke-QuietScriptsTestsInContainer` forwards the switch to its host run. A refused or failed exclusion is reported and the run goes on. In the same `finally` block, before the exclusion is removed and with or without one, `<run>/tmp` is deleted through [`Remove-QuietScriptsTemporaryDirectory`](ScriptsWorker.md); a failed deletion prints `Temporary directory: removal failed (<reason>); delete <path>`.
6. Hands the parallel worker to [ScriptsWorker.psm1](ScriptsWorker.md), even with one worker, so every run gets the live test lines, the counts and the discovered total; the single-process worker runs each work item. Under `-Coverage` the parallel worker starts one process per group of files, merges the commands the groups executed and applies the threshold to the whole: see [ScriptsTestShards.psm1](ScriptsTestShards.md). It starts a hidden UTF-8 `pwsh` worker with redirected `worker.stdout.log` and `worker.stderr.log`, opens the visible monitor unless `-Headless` is set, and supervises the worker through `Wait-WorkspaceWorker`.

7. Once the worker has ended, prints the failures of the saved `report.json` through `Write-QuietScriptsTestFailureSummary`: `Failures (<n>):`, then for at most 20 failures `[FAILED] <name> (<file name>)` and the first line of its message, cut at 200 characters, then `… and <k> more` and `Failure details: <run>/failures.log`. The worker prints every failure, but the supervisor forwards at most four lines of worker output per poll and six at the end, so a long list printed in one burst reached the console cut to its last entry.

It returns `{State, Passed, Failed, Partial, Seed, RunDirectory, Report, Incomplete, ExitCode}`.

The worker performs these steps:
1. Writes the `Running` status.
2. Sets `TEMP`, `TMP` and `TMPDIR` to the run's `tmp` directory, then `QUIETLY_TEST_SEED`, `QUIETLY_SCRIPTS_ROOT` and `QUIETLY_WORKSPACE_ROOT`.
3. Imports Pester globally from its pinned path and requires exactly one loaded instance, version 6.3.0 (`ScriptsTestPesterVersionMismatch` otherwise). When the configuration enables the test result, Pester's own export is turned off and the worker writes the JUnit report itself once its texts are XML-safe; a disabled test result writes no report at all.
4. Runs one `Invoke-Pester` from an empty dynamic module, not from this module. A work item of a parallel run (`Announce` in its request) first prints `Tests expected: <n>`: `Measure-QuietScriptsTestCount` runs Pester's discovery alone (`Run.SkipRun`) from the same module, quietly and without coverage or result file, and counts the tests whose filters select them, a skipped one included.
5. Saves `report.json`, the terminal `status.json` and `summary.json`.

The parallel worker sets the same temporary directory, which every item's worker inherits, plans the work items with [ScriptsTestShards.psm1](ScriptsTestShards.md) from the newest `durations.json` beside the run, runs them, and prints one progress line per finished item, `[<n>/<items>] <state> <item>: <passed> ✓, <failed> ✗, <skipped> ∞ (<seconds> s)`. While the items run, it reads each item's `output.log` ([`Read-QuietScriptsTestLiveShard`](ScriptsTestShards.md)) and prints one line per test as it ends, `[<mark>][<group>][<block> > <test>] <duration>`, with the test's duration, the mark `✓` passed, `✗` failed, `∞` skipped or `?` inconclusive, where the group is `G1`, `G2`… for a coverage group, and the test file key (with its part) otherwise. It keeps `status.json` current: `Passed` and `Failed` add the live results of the running items to the saved reports of the finished ones, `Expected` sums the announced counts, `ExpectedPartial` stays true until every item has announced its count, `Counters` gives the monitor's columns (`Passed`, `Failed`, `Skipped`, `Inconclusive` from every item's live results, since a saved report has no inconclusive count, and `Items` as `<finished>/<items>`), and `Case` reads `<run>/<expected>[+] test(s) run; <finished>/<items> work item(s) finished`. A finished item counts its saved report, which also counts failed blocks and containers. Finally it saves the merged `report.json`, `results.junit.xml`, `durations.json`, status and summary. Both workers print the structured failure details through the private `Write-QuietScriptsTestFailures`. Before the items start, it also starts `Invoke-QuietScriptsTestCountWorker` in its own process (`discovery.stdout.log`, `discovery.stderr.log`), on the processor the run leaves free: it discovers every planned file with the run's environment, configuration and Pester, and saves `expected.json` (`{Count}`). The worker prints `[info] Computing # tests...` when it starts the discovery. Once that file exists, it prints `[info] Found <n> tests (<seconds> s)`, the wall time since the discovery started, its process start included, and publishes this count as the exact expected total; until then, and for good when the discovery fails, the total adds up the items' own announcements and stays partial. A discovery still running when the items end is stopped with its process tree. When tests fail, it prints the name, file and message of each failure and writes them, with their stack traces, to `failures.log` in the run directory (UTF-8, LF): the console shows `Failure details: <path>` instead of the traces.

An exception becomes a `Crash` status. A timeout or a missing summary is recorded by `Wait-WorkspaceWorker` as `Timeout` or `Crash`.

## Dependencies and side effects

Imports ScriptsTests, RunToolCache, WorkspaceJson, ReportPaths, ScriptsWorker, ScriptsTestShards and Fix-WindowsDefender. Its side effects are those listed for [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md): the tool cache, the run directory, and the worker and monitor processes. The environment variables are set only inside the worker.

## Critical review and verdict

The worker command is passed as `-EncodedCommand` by ScriptsWorker, so paths with quotes or spaces cannot change the argument vector.

Pester runs the test files in its caller's session state. Called from this module, the trusted `ScriptsTests.psm1` imported here would shadow the copy the tests import from `QUIETLY_SCRIPTS_ROOT`, and every mutant of that library would survive. The empty dynamic module's command lookup falls through to the global scope, so the tests see what they import. Pester is imported globally so that `Describe` in that scope resolves to the pinned instance instead of autoloading another Pester from `PSModulePath`, which would start a second, nested run. The integration test asserts both points: the copy is resolved and exactly one Pester is loaded.

The integration test drives the real entry point in a child process against fixture suites. Eight files of `test/scripts/unit/lib/` also test the exports directly. They share the fixtures of `test/scripts/support/ScriptsTestRunnerFixture.psm1`, and `psmutant.config.json` lists them in this order, the fastest first, because a mutant runs them in that order [until a test fails](../Invoke-ScriptsMutation.md#configuration):

| Test file | Tests | Child process |
| --- | --- | --- |
| `Invoke-ScriptsTests.Failures.Tests.ps1` | `Write-QuietScriptsTestFailures`, `Write-QuietScriptsTestFailureSummary` | no |
| `Invoke-ScriptsTests.Engine.Tests.ps1` | `Resolve-QuietScriptsTestEngine`, `Invoke-QuietScriptsTestQuietLauncher` | no |
| `Invoke-ScriptsTests.Location.Tests.ps1` | `Resolve-QuietScriptsTestLocation`, `Get-QuietScriptsTestSkippedSelection`, `Invoke-QuietScriptsTestsInContainer` | no |
| `Invoke-ScriptsTests.Workers.Tests.ps1` | the three workers in the test process, over doubles; `Set-QuietScriptsTestTemporaryDirectory`, `Measure-QuietScriptsTestCount` | no |
| `Invoke-ScriptsTests.Tests.ps1` | `Split-QuietScriptsTestPath`, `Invoke-QuietScriptInvokeScriptsTests` | no |
| `Invoke-ScriptsTests.WorkerProcesses.Tests.ps1` | the count and the worker with the real Pester, an unreadable request | one `pwsh` per test |
| `Invoke-ScriptsTests.ParallelWorkerProcess.Tests.ps1` | the parallel worker end to end | a `pwsh` and its workers |
| `Invoke-ScriptsTests.ParallelWorkerCoverage.Tests.ps1` | the parallel worker measuring coverage | a `pwsh` and its workers |

A new test goes in the file of its function. A test that starts a process goes in one of the last three, never in a file listed before them.

The orchestrator runs with a supervisor double and covers the scripts root, existing run directories, the request and supervisor arguments, partial and incomplete runs, the generated seed, the default report directory, coverage and the monitor platform rule. The worker runs in its own pwsh with the pinned Pester for a green run, a failing run with structured failure details, and a crash on a Pester version mismatch. The orchestrator tests also cover the worker count and choice, the coverage fallback to one process, and the Defender exclusion: entered and removed even when the worker fails, a refused or failed exclusion reported, `-NoDefenderExclusion`, and the elevation prompt allowed only with `-AllowElevationPrompt`, never by an interactive run alone; Defender itself is always a double. The worker tests also cover a disabled test result (nothing written, even relative to the working directory), a failure message holding control characters, and an unreadable request (both workers stop before writing anything). The parallel worker runs in its own pwsh over four files with a recorded duration that splits one of them: a passing file in two parts, a failing file, a file whose worker dies and a file that reads the run status while the others finish. It checks the merged report and JUnit (both parts kept), durations, the order of the first item, the progress lines with parts and crashes, the live status, the temporary directory its workers see, that name and tag filters keep files whole, and that an unplannable run is recorded as a crash. `Set-QuietScriptsTestTemporaryDirectory` and `Write-QuietScriptsTestFailures` are tested directly. The module is the `InvokeScriptsTests` mutation target (Break 100).

Design note: `Initialize-QuietTestTools` runs before the run-directory collision check, so a rejected run directory can still trigger a tool download.

<!-- script-contract:begin -->
## Execution contract

Purpose: Splits each test path on commas and drops blank entries, so that 'a,b' selects two paths.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
