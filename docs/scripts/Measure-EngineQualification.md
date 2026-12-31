# Measure-EngineQualification.ps1

<!-- script-source:begin -->
Source file: [`Measure-EngineQualification.ps1`](../../scripts/Measure-EngineQualification.ps1)
<!-- script-source:end -->

## Purpose and usage

On a pull request the Windows coverage row runs `-PlanBatches -Measure Mutation -Reuse <directory> -BatchCount 24 -Concurrency 4 -RunDirectory <output> -OutputPath <outputs>`. It writes one report per reusable batch and a JSON array `pending` for the rest. The final merge always requires all 24 reports, and takes that array as `-Pending`: after a rerun, it then reads each batch from the report that the plan of this attempt names.

Measures the C# engine (`Quietly.Engine`, `src/Core/src/Quietly/engine`) with tools rather than hand-written catalogues, and reports three figures apart: line coverage, branch coverage and the mutation score.

- **Coverage** runs the four modes of the built C# engine case runner (`default`, `configuration`, `recall`, `telemetry`) under [coverlet.console](https://github.com/coverlet-coverage/coverlet) on a scratch copy of `lib/engine-tests`, merges them and counts the last coverlet JSON report, whose points it also writes to `coverage/points.json` so that the reports of several hosts can be joined.
- **Mutation** runs [Stryker.NET](https://stryker-mutator.io/) on a scratch copy of the engine sources. Stryker needs a VSTest project, so it drives the MSTest adapter `src/Core/test/Quietly.Tests/engine-case-tests`, which lists the runner's cases with `--list` and runs one per test with `--case`. The runner stays the single definition of the cases. The cases that start the engine as a process start the module's own build, so mutation needs the engine built for this host and refuses to start without it (`EngineNotBuilt`).

```powershell
pwsh -NoProfile -File scripts/Build-Workspace.ps1                                                   # the runner and the engine must be built and current
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1                                       # coverage only, about one minute
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Measure Mutation -Mutate '**/RecallOptions.cs'   # bounded mutation, partial
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Measure Coverage,Mutation -Concurrency 4         # full campaign: ask first, hours
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Measure Mutation -Batch 3 -BatchCount 8 -Concurrency 4   # one batch of a split campaign
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Measure Mutation -Batch 3 -BatchCount 8 -Concurrency 4 -Reuse .cache/engine-mutation   # reuse that batch's previous report, or say why not
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Merge artifacts/engine-mutation-batches           # one report from every batch
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Merge artifacts/engine-mutation-batches -Pending '[3,7]'   # batches 3 and 7 from their jobs, the others from the plan
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Merge artifacts/engine-coverage-hosts -Target 100   # one coverage report from every host
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Target 100                                       # fails when a figure is under 100 %
```

| Options | Behavior |
| --- | --- |
| `Measure` | `Coverage` (default), `Mutation`, or both, as an array or a comma list, in exactly that case: another case is refused. Mutation never runs unless named. |
| `Mutate` | Stryker mutate globs, for example `**/RecallOptions.cs` or `!**/Cmdlets/**`. A bounded selection is reported as partial. Requires `Mutation`. |
| `Batch`, `BatchCount` | Mutate only batch `Batch` (from 1) of the engine sources split into `BatchCount` batches. Both or neither; requires `Mutation`, excludes `Mutate`. The split is the same for every job of one revision: files go, heaviest first, to the batch with the least weight so far (then the fewest files, so none is left empty). A file weighs the seconds its mutants took, from `build/engine-mutation-times.json`, or an estimate from its size ([EngineMutationTimes.psm1](lib/EngineMutationTimes.md)), and each batch is selected by globs anchored at the engine folder (`**/engine/Cmdlets/RuntimeCommands.cs`). A batch counts exactly its files, compile errors included, and is reported as partial. |
| `Merge` | `engine-qualification.json` files, or directories searched for them, merged into one report instead of measuring; it refuses a report of another revision than the checkout. **Coverage reports of several hosts** (every input has coverage, and neither a batch nor a mutation) join into one coverage report: a line or a branch arm is covered when one host covered it, each runner mode is listed as `<host> <mode>`, and a host whose runner modes failed fails the result. It refuses a host measured twice, a report without its `coverage/points.json` and a single host. **Batches of one mutation campaign** merge into one report of the whole engine: it refuses a missing, repeated or out-of-range batch, a batch whose files differ from the split of the checkout, and a file counted by two batches. A failed batch is listed, its mutants are not counted, and the merged result is partial and failed. Excludes every option of a measurement. |
| `Reuse` | Directory of the previous report of the batch. The script then runs no mutant: when that report still stands for this checkout, it writes the report of this revision from it, with `Reused` naming the revision and the start of the run whose mutants ran, and applies `-Target` as usual. Otherwise it prints the reason, writes no report, returns nothing and succeeds: the caller runs the batch. Requires `-Measure Mutation`, `Batch` and `BatchCount`; takes `Concurrency`, `RunDirectory`, `SummaryPath` and `Target`, and refuses the other options of a campaign. |
| `OutputPath` | GitHub output file for `-Reuse`. A single batch appends `reused=true` or `reused=false`. A matrix plan appends `pending` and `reused_count`. |
| `PlanBatches` | Checks every batch of the earlier campaign in `-Reuse` before runners are assigned. It reads every `engine-qualification.json` below that directory, in ordinal path order, and keeps those of this host and of this number of batches. A batch tries its reports in that order until one stands, by the rules of a reused batch below: an earlier campaign can hold two reports of one batch after a rerun. Each batch that stands gets its report in `batch-<index>` of `-RunDirectory`, marked `Planned`. The other indices go to `pending`, a JSON array, with `reused_count`. A report that cannot be read is ignored, with one line: its batch runs. Requires `-Measure Mutation`, `-Reuse`, `-BatchCount`, `-RunDirectory` and `-OutputPath`, and refuses `-Batch`, `-Merge` and `-Mutate` (`EngineBatchPlanInvalid`). |
| `Pending` | With `-Merge` of mutation batches only: the `pending` output of `-PlanBatches` in this run attempt, or an empty text when no plan ran. The artifacts of a run outlive its attempts, so a rerun finds the reports of its earlier attempts beside its own, and a batch can have two: one that a job wrote and one that a plan restored. The merge then reads a batch that the array names from the report of its job, any other batch from the report marked `Planned`, and ignores the report of the other kind. With an empty text every batch comes from its job. Without the parameter every report counts, and two reports of one batch are refused (`EngineMergeBatchDuplicate`). An array that is no JSON array of distinct batch numbers of the campaign throws `EngineMergePendingInvalid: <text>`; beside coverage reports it throws `EngineMergePendingWithoutBatches`; without `-Merge`, `EnginePendingRequiresMerge`. |
| `Concurrency` | Stryker workers, 1 to 64, 2 by default. |
| `StrykerVerbosity` | Console log level of Stryker during a mutation run: `info` by default, or `debug` and `trace` to see each test session. The progress reporter always shows how many mutants are tested. |
| `RunDirectory` | New or empty output directory; `artifacts/engine-qualification/<UTC stamp>` by default. |
| `ToolsDirectory` | Cache of the pinned tools; `.cache/engine-tools` by default. |
| `Offline` | Requires the pinned archives in the cache; a miss fails with `ProfilerOfflineCacheMiss` before any process. |
| `TimeoutSeconds` | Deadline of each coverage mode (capped at 3600) and of the whole mutation campaign, 60 to 7200, 7200 by default. A full campaign is split with `-Batch` or `-Mutate`. |
| `SummaryPath` | Markdown file the report is also appended to, such as `$env:GITHUB_STEP_SUMMARY`. |
| `Target` | Percentage, 0 to 100, that the measured lines, branches and killed mutants must each reach. A figure the run did not measure counts for nothing. The script writes its report and appends `Target <n> %: met.` or `Target <n> %: not met: <figures>.` to the summary file, then throws `EngineQualificationBelowTarget` when a figure falls short. Killed mutants, not the Stryker score, because the qualification blocks on timeouts and runtime errors; the score is never under them. Without it, no figure fails the run. |

The run directory receives `engine-qualification.json` (every figure, the per-file gaps, every undetected mutant, the copied source files and their SHA-256) and `report.md`, plus `coverage/<mode>/coverage.json|coverage.cobertura.xml`, `coverage/points.json` (each line and branch arm of each source with its hits, relative to the workspace; a coverage merge writes only this file under `coverage/`) and `mutation/stryker/reports/mutation-report.json|html`. The script returns `LinePercent`, `BranchPercent`, `MutationScore`, `KilledPercent`, `Survivors`, `Partial`, `Failed`, `Json` and `Markdown`, and throws when a coverage mode or Stryker failed, and with `-Target` when a figure is under the target.

When a previous batch report is reused:

| Condition | Rule |
| --- | --- |
| Inputs | `MutationInputs` of the report equals that of the checkout: one SHA-256 over the Git-listed files of the Core module, the case projects and `recall-tools`; `global.json`, the shared MSBuild, package and NuGet files and the PowerShell host pins; the scripts that build the module and run the campaign; the pinned Stryker package; the host, the number of batches and the workers. A case can kill a mutant of one source through another, so any change of the engine or its cases runs every batch again. The Markdown files of those folders are left out, in any letter case of `.md`: no case and no build reads them, so a change of the module's README runs no batch. |
| Sources | the batch holds the same files. The table of times is not an input: a refresh runs again only the batches whose files changed |
| Result | the campaign completed and killed every mutant: no survivor, uncovered mutant, timeout, runtime error or pending mutant |
| Age | its mutants ran at most 30 days ago, counted from that run through every reuse, because the runner image is not an input |

How each figure is counted:

| Figure | Counted as |
| --- | --- |
| Lines, branches | distinct source lines per file, and branch arms keyed by class, method, line, IL offsets, path and ordinal, from coverlet's JSON report; a line listed by several methods keeps its highest count. Generated sources under `obj/` are excluded. A merge of hosts counts the union of their points |
| Stryker score | (Killed + Timeout) / (Killed + Timeout + Survived + NoCoverage) |
| Killed percent | Killed / (Killed + Timeout + Survived + NoCoverage + RuntimeError): the qualification blocks on timeouts and crashes |
| Compile errors, ignored | counted apart, never as kills; out-of-selection mutants are not counted at all |

Stryker stops a test session after 1.5 times the unmutated duration of its cases plus 600 seconds (`additional-timeout`). A session tests several mutants at once when no case covers two of them, and they share that one budget. The MSTest adapter runs each case on the thread pool and fails it after 40 seconds (`EngineCaseCatalog.CaseBound`), and the cases' own waits stop at 30 seconds, so a mutant that stalls a case fails that case and counts as killed, as long as the budget covers every stalled case of the session. When it does not, Stryker reports a timeout for the mutant whose case is running at that moment, which may stall nothing itself: with 180 seconds, a mutant that kept the live dashboard from starting stalled its five cases for 200 seconds, and a file watcher mutant of the same session was reported in its place. The margin also absorbs load: the workers each start PowerShell and the engine for every case, and a mutant reached outside any case, during case discovery, runs the whole suite. A stub child that a case starts exits by itself after 30 seconds, so one that a mutant leaves running cannot hold the test host's inherited handles and keep the run from ending. A mutant that crashes the test host still counts as a timeout, so a case that could recurse without bound, such as a predicate that re-enters itself, re-enters once only.

Errors: `EngineCasesNotBuilt`, `EngineNotBuilt`, `EngineCasesSummaryMissing`, `EngineCasesSummaryMalformed`, `EngineCoverageReportMissing`, `EngineCoverageEmpty` (coverlet instrumented no line, as for a build compiled on another host), `CoverletReportMalformed`, `CoverletReportOutsideWorkspace`, `CoveragePointsMalformed`, `EngineCoverageMergeHostRepeated`, `EngineCoveragePointsMissing`, `EngineCoverageMergeNeedsTwoHosts`, `EngineCaseAdapterMissing`, `StrykerReportMalformed`, `EngineMutateRequiresMutation`, `EngineBatchIncomplete`, `EngineBatchRequiresMutation`, `EngineBatchConflictsWithMutate`, `EngineBatchOutOfRange`, `EngineMutationBatchesExceedSources`, `EngineMergeConflictsWithMeasure`, `EngineMergeInputMissing`, `EngineMergeInputMalformed`, `EngineMergeNotBatch`, `EngineMergeRevisionMismatch`, `EngineMergeBatchCountMismatch`, `EngineMergeBatchOutOfRange`, `EngineMergeBatchDuplicate`, `EngineMergeBatchMissing`, `EngineMergeBatchFilesMismatch`, `EngineMergeFileOutsideBatch`, `EngineMergeFileOverlap`, `EngineMergePendingInvalid`, `EngineMergePendingWithoutBatches`, `EnginePendingRequiresMerge`, `EngineBatchPlanInvalid`, `EngineOutputPathRequiresReuse`, `EngineReuseRequiresBatch`, `EngineReuseConflictsWithMeasure`, `EngineRunDirectoryNotEmpty`, `EngineQualificationBelowTarget`, and the tool cache codes of [RunToolCache.psm1](lib/RunToolCache.md).

## Dependencies and side effects

Imports [EngineQualification.psm1](lib/EngineQualification.md). Downloads, on a cache miss, the pinned `coverlet.console` 10.1.1 and `dotnet-stryker` 5.2.0 archives from nuget.org into the tool cache, verified by SHA-256 before extraction; nothing is installed globally. Runs `dotnet` and `git` (read-only) through `Ci.Process.psm1`. Mutation runs `dotnet build` and `dotnet test` on the scratch copy only, which restores NuGet packages; the checkout's sources and binaries are never built, instrumented or mutated, and the engine built in `lib/engine` is only started. Writes only into the run directory, the tool cache, the `-SummaryPath` file and, with `-Reuse`, the `-OutputPath` file. A merge reads the batch or host reports, and the points of each host, and runs only `git` (read-only). A reuse reads the previous report, copies its Stryker reports into the run directory and also runs only `git`. `-WhatIf` returns before any import, download, process or write.

## CI wiring

[companions-ci.yml](../ci/github/script-companions-ci.md) runs this script whenever its plan qualifies Core in full. When a changed workflow alone qualifies Core, it measures the coverage and starts no batch ([New-CiImpactPlan](New-CiImpactPlan.md#mutation-campaigns-follow-what-they-read)):

1. **Coverage** uses reports from Windows and Linux. A pull request can reuse verified points from the same
   runner context when no input changed. Each host uploads `serard-lab-quietly-engine-coverage-host-<os>`.
   The report merges both hosts at `-Target 100` and lists the source of each reused measurement.
2. **Mutation** still requires every batch. When coverage runs, the Windows row can restore verified reports
   before scheduling. Remaining batches check their own seed before installing the build. A mutation-only
   request has no coverage row, so each batch checks its own seed. Manual campaigns run all batches.
   The merge validates the complete source split and enforces `-Target 100`. It passes the `pending` output of
   the plan as `-Pending`, so a rerun of the run, which finds the reports of its earlier attempts beside its own,
   still merges one report per batch.
   The plan reads the artifact `serard-lab-quietly-engine-matrix-seed`, which the merge job of an earlier green
   pull request run uploaded: every batch report with its Stryker reports, about 0.7 MiB zipped and 11 MB
   unpacked per batch (run 52203036677), so about 17 MiB zipped and 270 MB unpacked for 24 batches.
3. **Gate**: each of the three gated jobs fails when a figure it measured is under 100 %: lines or branches of both hosts joined for `engine-coverage-report`, the killed mutants of its batch for `engine-mutation`, those of the whole engine for `engine-mutation-report`. `engine-coverage` reports its host without a target. Each uploads its report first. `ci-status` waits for the four jobs: an uncovered line or branch, or one surviving mutant, blocks the merge.

The tools are downloaded each run and verified by SHA-256: no cache entry is added to the 10 GiB of the repository.

## Critical review and verdict

- Scope gap: coverage counts only what the C# runner reaches. The PowerShell Core suite drives the same assembly in-process and through the isolated engine process, so `Cmdlets/RecallCommands.cs`, `Cmdlets/WatchCommands.cs`, `EngineLifecycle.cs` and `ProcessChannels.cs` read as nearly uncovered here. Measuring them needs coverlet around the Core suite, a full companion campaign ([EngineQualification.psm1:1194](../../scripts/lib/EngineQualification.psm1#L1194)).
- Platform gap: one run measures one host, so `ConPtyChannel.cs` and the Unix-only branches reach 100 % only in the coverage merge of a Windows and a Linux run. A merge joins branch arms by IL offsets, which match when every host compiles the same sources with the same SDK; an arm that one host compiled differently only adds an arm to cover, never hides one. The CI mutation batches run on Windows only, where a mutant of a Unix-only line could only survive or time out, so each such line carries a `// Stryker disable once all : Unix only; ...` comment that gives the reason; the Linux tests still cover it.
- The batches are split by the seconds of `build/engine-mutation-times.json`, which only [Update-EngineMutationTimes.ps1](Update-EngineMutationTimes.md) refreshes: they drift as the engine and its cases change. A source is never split, so the slowest one bounds the campaign: divide a source that takes longer than an average batch. What costs most is a mutant that Stryker marks static, in a static initializer or reached while the cases are listed: it runs every case, about a minute on a hosted runner, instead of the cases that cover it. In run 51808742457 the slowest batch, 100 minutes, held the most, 92. The sizes behind an estimate are those of the checkout, the same on every host because `.gitattributes` checks text out with LF.
- Stryker.NET has no numeric literal mutator: it never produces mutants such as `1024L` to `1000L` that the hand-written catalogues (`Recall.Mutation.ps1`, `ConfigurationDelivery.Mutation.ps1`) do. Keep those catalogues until each of their mutants has a Stryker counterpart or a test that pins the value.
- Stryker's safe mode turns every mutant of a method into a compile error when one mutant breaks definite assignment (CS0165): `ConfigurationYaml.ReadAsync`, `ArgumentCommands.Parse` and `ConfigurationService.ValidateAsync` in the first run. They are blind spots, reported as `CompileError`, never as kills.
- A reused batch is evidence of an earlier run, not of this one: the report says so and names that run. The inputs leave out the runner image and the exact SDK that `global.json` rolls forward to, which the 30 days bound; start the workflow by hand to run every mutant.
- **Fixed defect, before any hosted run.** Commit 3df41772 let the plan of the matrix restore batches whose reports the merge then downloaded beside those of the batch jobs, under one artifact pattern. Artifacts outlive the attempts of a run, so a rerun in which a batch moved from a job to the plan, or back, gave the merge two reports of that batch and failed with `EngineMergeBatchDuplicate`. A report now says in `Planned` which of the two wrote it, and the merge takes `-Pending`.
- The seed of the plan is downloaded whole on every pull request run that qualifies Core, about 17 MiB. It keeps the Stryker reports so that a restored batch still shows every mutant: a seed without them would be smaller, by a size that was not measured, and a restored batch would show its counts only.
- The MTP runner of Stryker 5.2 is a preview; the adapter uses the stable VSTest runner ([EngineQualification.psm1:469](../../scripts/lib/EngineQualification.psm1#L469)).
- In a partial run a file counts only when Stryker selected one of its mutants that compiled, because Stryker reports compile errors for every file ([EngineQualification.psm1:534](../../scripts/lib/EngineQualification.psm1#L534)). A selected file whose every mutant failed to compile is therefore left out.
- A campaign longer than 7200 s, the limit of `Invoke-CiProcess`, must be split with `-Batch` or `-Mutate`.

Tests: `test/scripts/unit/lib/EngineQualification.Tests.ps1` covers every function with doubles, including generated round trips of the command line and of coverage points, generated Stryker reports, and malformed-input fuzzing. `test/scripts/integration/entrypoints/Measure-EngineQualification.Tests.ps1` runs the entry point in a child process: `-WhatIf` writes nothing, a selection without mutation, an unknown measure, an incomplete batch and a merge beside a measurement option fail before any write, an empty offline cache and a used run directory fail with their codes, a reuse without its batch, beside a campaign option or without a directory is refused, a reuse writes the report, the output and the summary of an unchanged batch and only the output of a changed one, a merge of two batch reports writes one report and appends it to the summary file, a merge after a rerun reads each batch from the report that `-Pending` names and refuses the same reports without it, `-Pending` without a merge is refused, and a merge of two host coverage reports writes one coverage report whose target fails under 100 %. No test runs the real tools: that is the measurement itself.

Verdict: a bounded, honest measurement with coded errors. It is development evidence for the measured scope, not qualification.

<!-- script-contract:begin -->
## Execution contract

Purpose: Measures the line and branch coverage (coverlet.console) and, on request, the mutation score (Stryker.NET) of the C# engine, and reports each one apart.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
