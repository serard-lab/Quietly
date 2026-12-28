# Measure-EngineQualification.ps1

<!-- script-source:begin -->
Source file: [`Measure-EngineQualification.ps1`](../../scripts/Measure-EngineQualification.ps1)
<!-- script-source:end -->

## Purpose and usage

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
| `OutputPath` | GitHub output file to which `-Reuse` appends `reused=true` or `reused=false`. Requires `Reuse`. |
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

Stryker stops a test after its unmutated duration times 1.5 plus 180 seconds (`additional-timeout`). The margin absorbs load, not stalls: six workers each start PowerShell and the engine for every case, and a mutant reached outside any case, during case discovery, runs the whole suite; with 45 seconds such mutants, an equivalent one among them, were reported as timeouts. The MSTest adapter runs each case on the thread pool and fails it after 40 seconds (`EngineCaseCatalog.CaseBound`), and the cases' own waits stop at 30 seconds, so a mutant that stalls a case fails that case and counts as killed before Stryker stops the run. A stub child that a case starts exits by itself after 30 seconds, so one that a mutant leaves running cannot hold the test host's inherited handles and keep the run from ending. A mutant that crashes the test host still counts as a timeout, so a case that could recurse without bound, such as a predicate that re-enters itself, re-enters once only.

Errors: `EngineCasesNotBuilt`, `EngineNotBuilt`, `EngineCasesSummaryMissing`, `EngineCasesSummaryMalformed`, `EngineCoverageReportMissing`, `EngineCoverageEmpty` (coverlet instrumented no line, as for a build compiled on another host), `CoverletReportMalformed`, `CoverletReportOutsideWorkspace`, `CoveragePointsMalformed`, `EngineCoverageMergeHostRepeated`, `EngineCoveragePointsMissing`, `EngineCoverageMergeNeedsTwoHosts`, `EngineCaseAdapterMissing`, `StrykerReportMalformed`, `EngineMutateRequiresMutation`, `EngineBatchIncomplete`, `EngineBatchRequiresMutation`, `EngineBatchConflictsWithMutate`, `EngineBatchOutOfRange`, `EngineMutationBatchesExceedSources`, `EngineMergeConflictsWithMeasure`, `EngineMergeInputMissing`, `EngineMergeInputMalformed`, `EngineMergeNotBatch`, `EngineMergeRevisionMismatch`, `EngineMergeBatchCountMismatch`, `EngineMergeBatchOutOfRange`, `EngineMergeBatchDuplicate`, `EngineMergeBatchMissing`, `EngineMergeBatchFilesMismatch`, `EngineMergeFileOutsideBatch`, `EngineMergeFileOverlap`, `EngineOutputPathRequiresReuse`, `EngineReuseRequiresBatch`, `EngineReuseConflictsWithMeasure`, `EngineRunDirectoryNotEmpty`, `EngineQualificationBelowTarget`, and the tool cache codes of [RunToolCache.psm1](lib/RunToolCache.md).

## Dependencies and side effects

Imports [EngineQualification.psm1](lib/EngineQualification.md). Downloads, on a cache miss, the pinned `coverlet.console` 10.1.1 and `dotnet-stryker` 5.2.0 archives from nuget.org into the tool cache, verified by SHA-256 before extraction; nothing is installed globally. Runs `dotnet` and `git` (read-only) through `Ci.Process.psm1`. Mutation runs `dotnet build` and `dotnet test` on the scratch copy only, which restores NuGet packages; the checkout's sources and binaries are never built, instrumented or mutated, and the engine built in `lib/engine` is only started. Writes only into the run directory, the tool cache, the `-SummaryPath` file and, with `-Reuse`, the `-OutputPath` file. A merge reads the batch or host reports, and the points of each host, and runs only `git` (read-only). A reuse reads the previous report, copies its Stryker reports into the run directory and also runs only `git`. `-WhatIf` returns before any import, download, process or write.

## CI wiring

[companions-ci.yml](../ci/github/script-companions-ci.md) runs this script whenever its plan qualifies Core in full:

1. **Coverage, every run**: `engine-coverage` measures on `windows-2025` and `ubuntu-26.04`, each from the build of its own system (`build-windows`, `build-linux`: coverlet instruments only a module whose sources exist on the host), appends `report.md` to the job summary and uploads the run directory, without the instrumented runner, as `serard-lab-quietly-engine-coverage-host-<os>` (a rerun replaces it). Each host covers its own platform branches only (`OperatingSystem.IsWindows()`), so `engine-coverage-report` joins both with `-Merge -Target 100` and uploads `serard-lab-quietly-engine-coverage-report-attempt<n>`.
2. **Mutation, every run**: once the merged coverage passed, `engine-mutation` runs `-Batch <n> -BatchCount 24 -Concurrency 4 -Target 100` on twenty-four `windows-2025` runners, each installing the Windows build of the run first and uploading `serard-lab-quietly-engine-mutation-<os>-batch<n>` (a rerun replaces it). `engine-mutation-report` merges them with `-Merge -Target 100` and uploads `serard-lab-quietly-engine-mutation-report-attempt<n>`. A pull request that does not qualify Core gets the campaign by checking **Engine mutation testing** in its CI checklist; it measures no coverage, so the batches start at once. Before its setup, each batch looks for the artifact of the same name that the newest run of its branch, else of the base or default branch, uploaded ([Select-MutationSeed.ps1](Select-MutationSeed.md)), and passes it to `-Reuse`. A reused batch skips its setup and its mutants and uploads its own report, which the next run can reuse in turn; the merged report names the revision each reused batch comes from. A failed lookup or download runs the batch, and a manual run always runs every batch.
3. **Gate**: each of the three gated jobs fails when a figure it measured is under 100 %: lines or branches of both hosts joined for `engine-coverage-report`, the killed mutants of its batch for `engine-mutation`, those of the whole engine for `engine-mutation-report`. `engine-coverage` reports its host without a target. Each uploads its report first. `ci-status` waits for the four jobs: an uncovered line or branch, or one surviving mutant, blocks the merge.

The tools are downloaded each run and verified by SHA-256: no cache entry is added to the 10 GiB of the repository.

## Critical review and verdict

- Scope gap: coverage counts only what the C# runner reaches. The PowerShell Core suite drives the same assembly in-process and through the isolated engine process, so `Cmdlets/RecallCommands.cs`, `Cmdlets/WatchCommands.cs`, `EngineLifecycle.cs` and `ProcessChannels.cs` read as nearly uncovered here. Measuring them needs coverlet around the Core suite, a full companion campaign ([EngineQualification.psm1:1098](../../scripts/lib/EngineQualification.psm1#L1098)).
- Platform gap: one run measures one host, so `ConPtyChannel.cs` and the Unix-only branches reach 100 % only in the coverage merge of a Windows and a Linux run. A merge joins branch arms by IL offsets, which match when every host compiles the same sources with the same SDK; an arm that one host compiled differently only adds an arm to cover, never hides one. The CI mutation batches run on Windows only, where a mutant of a Unix-only line could only survive or time out, so each such line carries a `// Stryker disable once all : Unix only; ...` comment that gives the reason; the Linux tests still cover it.
- The batches are split by the seconds of `build/engine-mutation-times.json`, which only [Update-EngineMutationTimes.ps1](Update-EngineMutationTimes.md) refreshes: they drift as the engine and its cases change. A source is never split, so the slowest one bounds the campaign: divide a source that takes longer than an average batch. What costs most is a mutant that Stryker marks static, in a static initializer or reached while the cases are listed: it runs every case, about a minute on a hosted runner, instead of the cases that cover it. In run 51808742457 the slowest batch, 100 minutes, held the most, 92. The sizes behind an estimate are those of the checkout, the same on every host because `.gitattributes` checks text out with LF.
- Stryker.NET has no numeric literal mutator: it never produces mutants such as `1024L` to `1000L` that the hand-written catalogues (`Recall.Mutation.ps1`, `ConfigurationDelivery.Mutation.ps1`) do. Keep those catalogues until each of their mutants has a Stryker counterpart or a test that pins the value.
- Stryker's safe mode turns every mutant of a method into a compile error when one mutant breaks definite assignment (CS0165): `ConfigurationYaml.ReadAsync`, `ArgumentCommands.Parse` and `ConfigurationService.ValidateAsync` in the first run. They are blind spots, reported as `CompileError`, never as kills.
- A reused batch is evidence of an earlier run, not of this one: the report says so and names that run. The inputs leave out the runner image and the exact SDK that `global.json` rolls forward to, which the 30 days bound; start the workflow by hand to run every mutant.
- The MTP runner of Stryker 5.2 is a preview; the adapter uses the stable VSTest runner ([EngineQualification.psm1:465](../../scripts/lib/EngineQualification.psm1#L465)).
- In a partial run a file counts only when Stryker selected one of its mutants that compiled, because Stryker reports compile errors for every file ([EngineQualification.psm1:530](../../scripts/lib/EngineQualification.psm1#L530)). A selected file whose every mutant failed to compile is therefore left out.
- A campaign longer than 7200 s, the limit of `Invoke-CiProcess`, must be split with `-Batch` or `-Mutate`.

Tests: `test/scripts/unit/lib/EngineQualification.Tests.ps1` covers every function with doubles, including generated round trips of the command line and of coverage points, generated Stryker reports, and malformed-input fuzzing. `test/scripts/integration/entrypoints/Measure-EngineQualification.Tests.ps1` runs the entry point in a child process: `-WhatIf` writes nothing, a selection without mutation, an unknown measure, an incomplete batch and a merge beside a measurement option fail before any write, an empty offline cache and a used run directory fail with their codes, a reuse without its batch, beside a campaign option or without a directory is refused, a reuse writes the report, the output and the summary of an unchanged batch and only the output of a changed one, a merge of two batch reports writes one report and appends it to the summary file, and a merge of two host coverage reports writes one coverage report whose target fails under 100 %. No test runs the real tools: that is the measurement itself.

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
