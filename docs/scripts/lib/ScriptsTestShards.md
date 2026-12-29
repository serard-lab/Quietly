# ScriptsTestShards.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsTestShards.psm1`](../../../scripts/lib/ScriptsTestShards.psm1)
<!-- script-source:end -->

Plans, runs and merges a parallel [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) run: one hidden `pwsh` worker per test file, or per part of a long file, at most `ThrottleLimit` at once. A coverage run starts one worker per group of files and merges their coverage. Import defines the functions without running anything.

## Purpose and usage

With `-CoveragePlan` the merge requires an exact partition of the current inventory across fresh and reused groups. Reused commands must belong to the fresh measurements. The threshold applies to their union. The report keeps the fresh case counts, `CoverageGroups` and `ReusedGroups`.

| Function | Role |
| --- | --- |
| `Get-QuietScriptsTestWorkerCount` | Workers for a run: the processor count minus two (at least 1) when `ThrottleLimit` is 0, never more than the files. |
| `ConvertTo-QuietScriptsTestKey` | A file's path relative to the tests root, with `/`, so durations survive another checkout. |
| `Read-QuietScriptsTestDurations` | Seconds per file from the newest `durations.json` beside the run (at most `Limit` readable ones; the newest value wins; unreadable, oversized and malformed records are skipped). |
| `Get-QuietScriptsTestLines` | The start line of each `It` command, read from the syntax tree: the line Pester's line filters match (`$MyInvocation.ScriptLineNumber`), even when `-ForEach` data or a line continuation moves the script block to a later line. None for a syntax error or a body that is not a literal script block. |
| `Get-QuietScriptsTestShardPlan` | Work items, longest first. Files without a recorded duration lead, largest first. A timed file longer than the target (the recorded total over twice the workers, at least `MinimumSeconds`) is split into parts, its `It` bodies dealt round-robin. Each part lists its own `Lines` and the `ExcludedLines` of the other parts. `-NoSplit` keeps files whole. |
| `Get-QuietScriptsCoverageGroups` | The work items of a coverage run: as many groups of whole files as `-Workers` asks, never more groups than files. The caller asks one group per worker, or at least eight with a coverage plan ([Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md)). The heaviest file goes to the lightest group; of two groups as light, the one with fewer files takes it. A file weighs its recorded duration, or its size at the recorded seconds per byte. `File` names a group by its first file, `Files` lists its files in plan order. |
| `New-QuietScriptsTestShardRequest` | The request of one item's worker: the run's tools, seed and roots, its file and, for a part, a Pester `Filter.ExcludeLine` of the other parts' lines, without coverage. For a coverage group: its files, the coverage targets of the run, `CoverageCommands` set and no threshold of its own. Every item's request sets `Announce`, so that its worker first prints `Tests expected: <n>`, and carries the run's `EngineManifest` and `TimeoutSeconds`, which only a Quietly launcher reads. |
| `Read-QuietScriptsTestShard` | An item's saved report and JUnit document, or why they cannot be used, and the commands a coverage group saved (`coverage.commands.json`). |
| `Merge-QuietScriptsTestShardReports` | One report of the shape `ConvertTo-QuietScriptsTestReport` returns, in plan file order. |
| `Merge-QuietScriptsCoverageGroupReports` | The report of a coverage run: the groups' tests merged as work items, and `Coverage` (`Percent`, `Target`, `Met`, `Analyzed`, `Executed`, `Missed`) computed over the commands that at least one group executed. |
| `Format-QuietScriptsCoverageSummary` | The one line a coverage run prints: percentage, analyzed commands, target and the first three missed commands. |
| `Merge-QuietScriptsJUnitDocuments` | One JUnit document: every suite renumbered under a root that sums them. |
| `New-QuietScriptsTestLiveShard` | The live reading state of one running item: its `output.log`, its label, its `Passed`, `Failed` and `Skipped` counts so far, its announced `Expected` count, `Finished`, and `Tests`: each test read from the worker's own output, `{Blocks, Milliseconds}` with its blocks outermost first and its duration (0 without one), in the order it ran. |
| `New-QuietScriptsTestRelayState` | The parsing state of a launcher that relays one item's tests to the run: its open blocks and its counts, without a label or a log. |
| `Add-QuietScriptsTestLiveLine` | Applies one line of the item's detailed Pester output. `Tests expected: <n>` sets `Expected` and returns nothing: only the run's discovered total is printed. `Describing` and `Context` lines open a block at their indentation and close the blocks indented as much or more. A result line belongs to the open blocks indented at least two spaces less than itself, which holds for Pester 6 (one space a level) and for two spaces a level. A result line `[+]`, `[-]`, `[!]` or `[?]` counts a passed, failed, skipped or inconclusive test and returns `[<mark>][<label>][<block> > … > <test>] <duration>`, where the mark is `✓` (U+2713) passed, `✗` (U+2717) failed, `∞` (U+221E) skipped or `?` inconclusive, and the duration is the one Pester printed for the test, without its test and setup split, in the `Format-RunDuration` format (`190ms`, `2s`, `1m3s`); a result line without a duration gets none. A line a launcher relayed, `[<mark>][<block> > … > <test>]` with or without its duration, counts the same way and gets the label. A relay state returns `[<mark>][<block> > … > <test>] <duration>` for a result line instead, returns the `Tests expected: <n>` line itself, and reads relayed lines as any other line. Other lines return nothing. |
| `Read-QuietScriptsTestLiveShard` | Reads what the item's worker appended to its log since the last call, every complete line through `Add-QuietScriptsTestLiveLine`, and returns their events one by one. An incomplete last line and an incomplete UTF-8 sequence wait for the next call; a missing log reads as empty. |
| `Invoke-QuietScriptsTestShards` | Runs the items through `Start-QuietScriptsWorkerProcess` ([ScriptsWorker.psm1](ScriptsWorker.md)), each in `<run>/shards/NNNN` with `-WorkerFunction` (`Invoke-QuietScriptsTestWorker` by default, or a launcher that runs it), and calls `OnShard` after each one. At every poll, at most every 100 ms, it first calls `OnTick` with the running items `{Item, Index, Directory, Process, Clock}`, an item whose worker just exited included: the caller reads its last output before its result. Two private adapters wait at most 100 ms for a worker to exit (`Wait-QuietScriptsTestShardExit`) and kill a worker with its process tree (`Stop-QuietScriptsTestShardWorker`). |

The worker started for each item is the ordinary `Invoke-QuietScriptsTestWorker`: it counts the tests its filters select (`Measure-QuietScriptsTestCount`, a discovery without run), then runs Pester once over its files and saves its own `report.json`, `results.junit.xml`, status and output logs. When the run has a built Core engine, each item's process is a Quietly launcher that runs this same worker through `Invoke-Quietly` and relays its tests to the item's `output.log` ([Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md)).

## Dependencies and side effects

Imports ScriptsTests (Pester configuration, XML-safe text), ScriptsWorker and WorkspaceJson. Only `Invoke-QuietScriptsTestShards` has effects: it creates the item directories and their `request.json`, and starts and supervises the worker processes. When it ends early, for example on an exception or Ctrl+C, it kills the workers still running together with their process trees.

## Critical review and verdict

- **Isolation.** Each item starts from a clean process, so no test file shares session state, environment variables or loaded modules with another. A test that only passed because an earlier file prepared something now fails, which is the intended effect.
- **Split files.** Each part discovers every test of the file and runs only its own, the rest counted as NotRun (checked against Pester 6). A part excludes the other parts' lines instead of including its own: Pester runs a test included by line explicitly, even when its `-Skip` condition holds. When no part failed, the merge requires every part to discover the same number of tests and the parts together to run each of them once. Otherwise the run is incomplete. A part whose setup fails is not checked further: it already fails the run. Name and tag filters exclude tests by themselves, so a filtered run keeps files whole.
- **Failures stay visible.** An item without a usable report counts as one failure, makes the run incomplete, and adds one failed test case to the JUnit document.
- **Planning is a heuristic.** Recorded durations are wall-clock seconds measured under the run's own load. The first run has none and does not split any file.
- **Measured scope.** The unit suite (125 files) took 6 min 13 s with 12 workers and 6 min 24 s with 6, on a machine with 6 physical cores and 12 threads. Throughput stops at the physical cores, and each test runs about four times slower than alone. The longest file bounds the run unless it is split.
- **Coverage across processes.** Pester measures coverage inside one process. A coverage group saves each analyzed command with its extent, executed or missed; the merge counts a command as executed when any group executed it. The merged percentage is therefore the one a single process would report, provided each test behaves the same in its group as in the whole run. The groups must list the same commands: a group without commands, or with other commands, leaves the coverage unknown and the run incomplete, never a guessed percentage. Measured on seven test files: one process and three groups executed the same 1 791 of 25 167 commands.
- **Why groups and not files.** Preparing and reporting coverage of the 128 libraries (about 25 000 commands) cost a process about 40 s on the development machine, whatever it ran. One process per file would pay that for each of the 175 files.
- **What a group costs on a hosted runner.** In hosted run 52214614579, each host ran the 241 files as three groups on three workers. The time of a process outside its tests, which is the start, the preparation and the report of the coverage, was 66 s on Ubuntu, 91 s on Windows and 98 s on Alpine: the wall time of the three processes minus the time of their JUnit containers, divided by three. A run with a coverage plan deals at least eight groups, so it pays that five more times: by this figure about two to three minutes more on three workers for a run that reuses nothing. That is an estimate: no hosted run has measured eight groups yet. In return, a change of one test file leaves seven groups to the next run instead of two.
- **No merged JaCoCo file.** Each group writes its own partial `coverage.xml`. The commands no group executed are in `report.json` (`Coverage.Missed`).
- **Mutation.** The `ScriptsTestShards` target covers every exported function, at Break 100. The two process adapters are outside it. The scheduler tests run it in a separate runspace with a 30-second watchdog, so a mutant that loops forever fails its test instead of timing out. The two in-process scheduler tests, which measure the coverage of the real adapters, have no watchdog: they come last in the file, so a mutation run, which stops at its first failure, meets the watchdog tests first.

Tests: [`unit/lib/ScriptsTestShards.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsTestShards.Tests.ps1) covers the worker count, keys, duration history (newest wins, malformed records, limit), test lines (multi-line `-ForEach`, line continuations, syntax errors, non-literal bodies, and a contract run of the real pinned Pester in a child process proving that excluding every line but one runs that line's tests, that together they run all of them, and that a skipped test stays skipped), plan order and splitting, the item request, shard reading, report merging (whole files, crashes, malformed counts, missing parts, split invariant), JUnit merging, and the scheduler with a stand-in worker module: throttle, start order, callbacks, a missing report and an interruption that kills the running worker with its child process.

Fixed defect: the function was named `Get-QuietScriptsTestBodyLines` and returned the line of each `It` script block. Pester filters on the `It` command line instead, so a split file never ran a test whose `-ForEach` data or line continuation spans several lines; the merge then reported the file as incomplete (`its N parts did not run each discovered test exactly once`). The function now returns the command line and was renamed `Get-QuietScriptsTestLines`.

Fixed defect: a part selected its tests with `Filter.Line`. Pester treats a test included by line as explicitly chosen and runs it despite `-Skip`, so on Linux a split file ran its Windows-only tests (`-Skip:(!$IsWindows)`) and failed them. A part now excludes the other parts' lines with `Filter.ExcludeLine`, which leaves `-Skip` in force.

Fixed defect: `Read-QuietScriptsTestShard` read `report.json`, `results.junit.xml` and `status.json` with `Get-Content` inside `try`/`catch`, without `-ErrorAction Stop`. A missing or locked file is a non-terminating error, which the `catch` never saw: it went to the error stream of the run, as `Get-Content: Cannot find path …` lines in the worker logs and the mutation monitor, although the function then handled the absence. A `report.json` that another process held also came back without a report and without a reason. Each read now passes `-ErrorAction Stop`, so the `catch` handles the file: no error record, and a held report counts as `report.json is unreadable` ([ScriptsTestShards.psm1:267](../../../scripts/lib/ScriptsTestShards.psm1#L267)).

[`unit/lib/Invoke-ScriptsTests.ParallelWorkerProcess.Tests.ps1`](../../../test/scripts/unit/lib/Invoke-ScriptsTests.ParallelWorkerProcess.Tests.ps1) runs the parallel worker end to end over four files.

<!-- script-contract:begin -->
## Execution contract

Purpose: Number of worker processes run at once: every processor but two unless limited, never more than the files.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
