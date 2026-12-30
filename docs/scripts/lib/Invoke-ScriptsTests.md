# Invoke-ScriptsTests.psm1

<!-- script-source:begin -->
Source file: [`lib/Invoke-ScriptsTests.psm1`](../../../scripts/lib/Invoke-ScriptsTests.psm1)
<!-- script-source:end -->


Implements the launcher of [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md). It exports `Split-QuietScriptsTestPath` (splits a comma-joined `-Path`, which `pwsh -File` passes as one string, into its paths; both the host and the container run use it) and `Invoke-QuietScriptInvokeScriptsTests` (the launcher of a run on this host). Import defines the commands without running anything.

The rest of a run is in four libraries, each a mutation target with its own tests:

| Library | Holds |
| --- | --- |
| [ScriptsTestLocation.psm1](ScriptsTestLocation.md) | host or container, the container run and its Windows complement, which calls this launcher |
| [ScriptsTestEngine.psm1](ScriptsTestEngine.md) | the Core engine a run can dogfood, and the launcher of a work item through `Invoke-Quietly` |
| [ScriptsTestWorkers.psm1](ScriptsTestWorkers.md) | the parallel worker this launcher supervises, the single-process worker of each work item, the discovery |
| [ScriptsTestFailures.psm1](ScriptsTestFailures.md) | the failure lists of a worker and of this launcher |

The run dogfoods Quietly when it can. The launcher asks [`Resolve-QuietScriptsTestEngine`](ScriptsTestEngine.md) for this checkout's Core engine, writes `EngineManifest` and `TimeoutSeconds` into `request.json`, and prints `Runner: Invoke-Quietly (<manifest>)` or `Runner: direct processes (Quietly engine unavailable: <reason>)`. With an engine, the parallel worker starts each work item through the Quietly launcher instead of the single-process worker.

`-Quietly auto|on|off` (from `scriptsTests.quietly` of [`.container.yaml`](ContainerConfiguration.md)) controls that choice. `auto` is as above. `on` throws `ScriptsTestQuietlyUnavailable: <reason>` before any effect when the engine is missing or stale. `off` never looks for the engine. The parameter takes these values in lowercase only, as the configuration does: PowerShell's default, case-insensitive `ValidateSet` let `-Quietly ON` through, and the run then fell back to `auto`, silently bypassing the engine requirement. The launcher declares no default for it: without a value it runs as `auto`, and a default there would be a literal that no test could tell from its absence. The defaults and the validations of the functions of these libraries whose `param()` holds one are judged by PSMutant, because the first statement of each body shares that line: see [Invoke-ScriptsMutation](../Invoke-ScriptsMutation.md#configuration).

When no `-Seed` is given, the run draws one from 1 to 2147483646. The default run directory ends with six random hexadecimal digits. Both come from `Get-QuietScriptsTestRandom`, which the tests replace to pin these bounds.

## Purpose and usage

A coverage run deals one group of files per worker. With `-CoveragePlan`, which the automatic pull request runs pass, it deals at least eight groups when there are enough files, so that a later run measures again only the groups that a change reaches. The throttle still bounds concurrent processes. Only new measurements count towards the test totals. Each more group costs one more preparation of the coverage: [ScriptsTestShards.md](ScriptsTestShards.md) gives the measured cost of one and the estimate for eight.

The launcher performs these steps in order:
1. Validates the plan, the coverage targets and the monitor platform before any effect. The platform comes from the private adapter `Test-QuietScriptsTestsWindowsHost`, which tests replace to cover both platforms anywhere.
2. Prepares the pinned Pester through `Initialize-QuietTestTools`.
3. Creates a new run directory, by default `<report root>/scripts-tests/<UTC yyyyMMdd-HHmmss>-<6 random hex digits>`. A relative `-RunDirectory` is resolved against the PowerShell location, not the process directory: an editor terminal starts with a lower-case drive letter there, and `TestDrive`, which lives under the run directory, would then differ in case from every path a test resolves from its location.
4. Writes `request.json` (plan, seed, roots, pinned module path, Pester configuration, worker count from `-ThrottleLimit` and the run's `tmp` directory).
5. Unless `-NoDefenderExclusion` is set, on Windows, asks [Fix-WindowsDefender.psm1](Fix-WindowsDefender.md) to exclude `<run>/tmp` from Defender scanning; it removes that exclusion in a `finally` block once the worker ends. It passes `-AllowElevationPrompt` on only when the run was given it, so an unelevated run asks for elevation only when told to, with or without a monitor; the container run of [ScriptsTestLocation.psm1](ScriptsTestLocation.md) forwards the switch to its host run. A refused or failed exclusion is reported and the run goes on. In the same `finally` block, before the exclusion is removed and with or without one, `<run>/tmp` is deleted through [`Remove-QuietScriptsTemporaryDirectory`](ScriptsWorker.md); a failed deletion prints `Temporary directory: removal failed (<reason>); delete <path>`.
6. Hands `Invoke-QuietScriptsParallelTestWorker` of [ScriptsTestWorkers.psm1](ScriptsTestWorkers.md) to [ScriptsWorker.psm1](ScriptsWorker.md), even with one worker, so every run gets the live test lines, the counts and the discovered total. It starts a hidden UTF-8 `pwsh` worker with redirected `worker.stdout.log` and `worker.stderr.log`, opens the visible monitor unless `-Headless` is set, and supervises the worker through `Wait-WorkspaceWorker`.
7. Once the worker has ended, prints the failures of the saved `report.json` through [`Write-QuietScriptsTestFailureSummary`](ScriptsTestFailures.md): at most 20 of them, then `Failure details: <run>/failures.log`.

It returns `{State, Passed, Failed, Partial, Seed, RunDirectory, Report, Incomplete, ExitCode}`. A timeout or a missing summary is recorded by `Wait-WorkspaceWorker` as `Timeout` or `Crash`.

## Dependencies and side effects

Imports ScriptsTests, RunToolCache, WorkspaceJson, ReportPaths, ScriptsWorker, ScriptsTestShards, Fix-WindowsDefender, ScriptsTestEngine and ScriptsTestFailures. It names ScriptsTestWorkers by path, for the worker process, and does not import it; ScriptsTestLocation imports this library, never the reverse. Its side effects are those listed for [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md): the tool cache, the run directory, and the worker and monitor processes. The environment variables are set only inside the worker.

## Critical review and verdict

The worker command is passed as `-EncodedCommand` by ScriptsWorker, so paths with quotes or spaces cannot change the argument vector.

The library was one file that also held the placement, the engine, the workers and the failure lists. PSMutant chooses the tests of a mutant by its module, so each of its 604 mutants ran the tests of all of them, the child-process tests of the workers included, and its CI batch passed its time limit. Each part is now a module that its own test file judges: see [Invoke-ScriptsMutation](../Invoke-ScriptsMutation.md#configuration).

The integration test drives the real entry point in a child process against fixture suites. [`unit/lib/Invoke-ScriptsTests.Tests.ps1`](../../../test/scripts/unit/lib/Invoke-ScriptsTests.Tests.ps1) tests the two exports directly, with a supervisor double and the fixtures of `test/scripts/support/ScriptsTestRunnerFixture.psm1`; no test of that file starts a process. It covers the scripts root, existing run directories, the request and supervisor arguments, the library and function of the supervised worker, partial and incomplete runs, the generated seed, the default report directory, coverage and its plan, the monitor platform rule, the worker count, the throttle limit and its bounds, the `-Quietly` settings, the report and the log given to the failure summary, and the Defender exclusion: entered and removed even when the worker fails, a refused or failed exclusion reported, `-NoDefenderExclusion`, and the elevation prompt allowed only with `-AllowElevationPrompt`, never by an interactive run alone; Defender itself is always a double. The module is the `InvokeScriptsTests` mutation target (Break 100).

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
