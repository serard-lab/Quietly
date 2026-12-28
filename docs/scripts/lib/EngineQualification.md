# EngineQualification.psm1

<!-- script-source:begin -->
Source file: [`lib/EngineQualification.psm1`](../../../scripts/lib/EngineQualification.psm1)
<!-- script-source:end -->

## Purpose

A single matrix plan (`Restore-QuietEngineMutationCampaign`) shares the source digest and batch assignment across all its calls to `Restore-QuietEngineMutationBatch`. Each report still has to pass the file, score and age checks. A restored report says in `Planned` whether the plan or the job of the batch wrote it, which lets the merge of a rerun choose one report per batch. Merged coverage reports name the originating run and revision for each reused host in `ReusedHosts`.

Every function of [Measure-EngineQualification.ps1](../Measure-EngineQualification.md): coverage of the C# engine with coverlet.console over the built engine case runner, mutation with Stryker.NET through the MSTest adapter, split into batches and merged back when CI spreads the campaign over several jobs, and the JSON and Markdown report that keeps line, branch and mutation figures apart.

## Usage

```powershell
Import-Module ./scripts/lib/EngineQualification.psm1 -DisableNameChecking -ErrorAction Stop
Invoke-QuietEngineQualification -WorkspaceRoot . -Measure Coverage
Invoke-QuietEngineQualification -WorkspaceRoot . -Measure Mutation -Mutate '**/RecallOptions.cs' -Concurrency 2
ConvertFrom-QuietCoverletReport -Path coverage.json -WorkspaceRoot .
ConvertFrom-QuietStrykerReport -Path mutation-report.json -SourceRoot <scratch root> -Partial
Invoke-QuietEngineQualification -WorkspaceRoot . -Measure Mutation -Batch 2 -BatchCount 8 -Concurrency 4
Restore-QuietEngineMutationBatch -WorkspaceRoot . -Path .cache/engine-mutation -Batch 2 -BatchCount 8 -Concurrency 4
Restore-QuietEngineMutationCampaign -WorkspaceRoot . -Path .cache/engine-matrix -BatchCount 8 -Concurrency 4 -RunDirectory artifacts/engine-reused
Merge-QuietEngineQualification -WorkspaceRoot . -Path artifacts/engine-mutation-batches
Merge-QuietEngineQualification -WorkspaceRoot . -Path artifacts/engine-mutation-batches -Pending '[3,7]'
Merge-QuietEngineQualification -WorkspaceRoot . -Path artifacts/engine-coverage-hosts
```

| Function | Role |
| --- | --- |
| `Get-QuietEngineCaseModes` | the four runner modes and their arguments, built from the Core module root and a runtime identifier |
| `ConvertTo-QuietEngineCommandLine` | joins a vector into the one string that coverlet's `--targetargs` takes, quoted by the Windows and .NET rules |
| `ConvertFrom-QuietEngineCaseSummary` | reads the runner's last `{"Passed":...}` line among a tool's lines |
| `Get-QuietEngineCoverageArguments` | the coverlet vector of one mode: `--include [Quietly.Engine]*`, `--exclude-by-file **/obj/**`, JSON and Cobertura, `--merge-with` the previous mode |
| `ConvertFrom-QuietCoverletReport` | every line and branch arm of a coverlet JSON report by source relative to the workspace, a line of several methods at its highest count, each arm keyed by class, method, line, IL offsets, path and ordinal; refuses a source outside the workspace |
| `Read-QuietCoveragePoints`, `Write-QuietCoveragePoints` | `coverage/points.json`, schema 1: hits by line number and by arm key, per source |
| `Merge-QuietCoveragePoints` | the union of the points of several hosts, each line and arm at its highest count |
| `ConvertTo-QuietCoverageTotals` | covered and valid lines and arms, in total and by file, the most missed first |
| `Invoke-QuietEngineEnvironment` | sets process variables for one block and restores them, an absent one included |
| `Invoke-QuietEngineCoverage` | copies `lib/engine-tests`, runs the four modes, chains the merges, counts the last JSON report and writes its points; refuses a report without any line (`EngineCoverageEmpty`) |
| `Copy-QuietEngineMutationSources` | copies the Git-listed sources of the engine, the runner, the adapter and `recall-tools`, and points `global.json` SDK paths at the checkout |
| `New-QuietEngineStrykerConfig` | `stryker-config.json`: VSTest runner, per-test coverage, Standard level, 100 % thresholds, progress, JSON, HTML and clear-text reporters, console verbosity (`info`, `debug` or `trace`), optional mutate globs |
| `ConvertFrom-QuietStrykerReport` | counts by status, scores, undetected mutants; drops what the mutate filter removed, and with `-Selected` counts exactly the named files |
| `Invoke-QuietEngineMutation` | runs Stryker from the adapter copy with `QUIETLY_ENGINE_CASES_MODULE_ROOT` and `QUIETLY_RECALL_TEST_ROOT`; refuses a module without the engine built for this host (`EngineNotBuilt`). `TestedSeconds` counts from the line that starts the mutants, so without the builds and the coverage |
| `Get-QuietEngineMutationSources` | the Git-listed C# sources of the engine, with path, size and hash |
| `Get-QuietEngineMutationBatches` | splits those sources into batches of similar duration, by the weights of [EngineMutationTimes.psm1](EngineMutationTimes.md), the same for every job of one revision, with globs anchored at `engine/` |
| `Get-QuietEngineMutationInputs` | one SHA-256 over everything that decides the result of a batch: the Core module, the case projects, the build and package pins, the scripts of the campaign, the Stryker package, the host, the number of batches and the workers; without the Markdown files of the module and of the case projects. A batch measurement records it as `MutationInputs` |
| `Get-QuietEngineMutationReuseRefusal` | why a previous batch report cannot stand for the checkout, or nothing: other inputs or sources, an incomplete campaign, a mutant not killed, mutants that ran more than 30 days ago, a malformed report |
| `Restore-QuietEngineMutationBatch` | writes the report of this revision from a previous one that nothing refuses, with `Reused` naming the run whose mutants ran, and copies its Stryker reports; otherwise prints the reason and returns nothing. The report holds `Planned`: true with `-Planned`, which only the plan of the matrix passes, false for the job of the batch. `-Campaign` is the memo of one plan: the split and the inputs of the checkout, computed once |
| `Restore-QuietEngineMutationCampaign` | the plan of the matrix: reads every `engine-qualification.json` below a directory in ordinal path order, keeps those of this host and of this number of batches, and lets each batch try its reports in that order until one stands (`Restore-QuietEngineMutationBatch -Planned`, into `batch-<index>` of the run directory). Returns `Pending` and `Reused`, the batch numbers in order. A missing directory holds no report; a report that cannot be read is ignored with one line, and its batch runs |
| `Merge-QuietEngineQualification` | one report from the coverage reports of several hosts (every host once, each with its points, at least two; modes named `<host> <mode>`), or from the reports of every batch (every batch once, the split of the checkout, no file counted twice); every report of the checkout's revision. With `-Pending`, the JSON array of the batches that the plan of this attempt left to the jobs, a batch that it names is read from the report of its job and any other batch from the report marked `Planned`; the report of the other kind is ignored, since an earlier attempt of the run left it. An empty text takes every batch from its job. It refuses anything but a JSON array of distinct batch numbers of the campaign (`EngineMergePendingInvalid: <text>`), and coverage reports (`EngineMergePendingWithoutBatches`) |
| `Get-QuietEngineQualificationBlockers` | what keeps the measurement from the 100 % requirements |
| `Get-QuietEngineQualificationShortfall` | the measured lines, branches and killed mutants under a target, in that order, as `<figure> <value> %` with an invariant decimal point; an unmeasured figure falls short of nothing |
| `Format-QuietEngineQualificationMarkdown` | `report.md`, with invariant percentages |
| `Invoke-QuietEngineQualification` | prepares the pinned tools, measures the whole engine, a glob selection or one batch, writes `engine-qualification.json` and `report.md`; `-Measure` takes `Coverage` and `Mutation` in that exact case |

## Dependencies

`Ci.Process.psm1` (processes), `RunToolCache.psm1` (pinned tools, `Get-RunEngineQualificationPackages`), `WorkspaceJson.psm1`, `RunEncoding.psm1`, `SourceIdentity.psm1` (Git listing and revision), `EngineMutationTimes.psm1` (weights of the batches). Native: `dotnet` and `git`. Network: nuget.org on a tool cache miss, and NuGet restore of the scratch copy during mutation.

## Side effects

Writes only into the run directory and the tool cache; a merge or a reuse only into its run directory. Sets process environment variables for the duration of one tool call and restores them. Never builds, instruments or mutates the checkout: coverage instruments a copy of `lib/engine-tests`, mutation builds a copy of the sources.

## Findings

- SCOPE: coverage is that of the C# runner only; the Core suite's PowerShell paths and the native PTY path are reported as outside the scope ([EngineQualification.psm1:1194](../../../scripts/lib/EngineQualification.psm1#L1194)).
- DESIGN: the partial-run rule of `ConvertFrom-QuietStrykerReport` relies on Stryker's status reason text `Removed by mutate filter` ([EngineQualification.psm1:527](../../../scripts/lib/EngineQualification.psm1#L527)); a Stryker release that renames it would count out-of-selection mutants as ignored. The pin to 5.2.0 holds it.
- DESIGN: tool versions in the report text are literal strings beside the catalogue of `RunToolCache.psm1`; a bump changes both.
- LIMIT: one host per measurement; a coverage merge joins hosts by source path and branch arm key. The keys hold IL offsets, so they match only when the hosts compile the same sources with the same SDK; a mismatch adds arms to cover and never hides one.
- DESIGN: the inputs of a reuse are listed by hand in `Get-QuietEngineMutationInputs`. A new file that the campaign reads outside the listed folders must be added there, or a change to it would not run the batches again. The module lists itself, so a change here always does. The Markdown files of the listed folders are left out ([EngineQualification.psm1:714](../../../scripts/lib/EngineQualification.psm1#L714)): hosted run 52203036677 ran the 24 batches again, for more than 11 hours of runner time, when only the README of the Core module had changed. A case that starts to read a Markdown file of the module would need that file back among the inputs.
- FIXED, before any hosted run: commit 3df41772 let the plan of the matrix restore reports that the merge downloaded beside those of the batch jobs. The artifacts of a run outlive its attempts, so in a rerun a batch that moved from a job to the plan, or back, had two reports and the merge threw `EngineMergeBatchDuplicate`. `Planned` and `-Pending` now name the one that stands. The plan of that commit also stood inline in the entry script, where no test measured it: it is `Restore-QuietEngineMutationCampaign`.
- DESIGN: `-Pending` is the output of the plan job of the same run. A rerun of the failed jobs alone keeps the output of the plan of the earlier attempt, and the reports it uploaded then: the merge reads each batch from the same kind of report as in that attempt. A rerun whose plan restores nothing uploads no report, and its merge ignores the ones that the earlier plan left.
- DESIGN: batches are balanced by a reviewed table of measured times, not by the last run, so every job computes the same split; a merge recomputes the split from the checkout, so it must run on the measured revision.

## Verdict

Small orchestration over two pinned tools, with parsers that reject malformed input by code and are tested with generated and malformed reports. Ready for local and hosted use within its stated scope.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the four modes of the C# engine case runner and the runner arguments of each, in run order.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
