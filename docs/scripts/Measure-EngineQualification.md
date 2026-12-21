# Measure-EngineQualification.ps1

<!-- script-source:begin -->
Source file: [`Measure-EngineQualification.ps1`](../../scripts/Measure-EngineQualification.ps1)
<!-- script-source:end -->

## Purpose and usage

Measures the C# engine (`QuietCli.Engine`, `src/Core/src/Quietly/engine`) with tools rather than hand-written catalogues, and reports three figures apart: line coverage, branch coverage and the mutation score.

- **Coverage** runs the four modes of the built C# engine case runner (`default`, `configuration`, `recall`, `telemetry`) under [coverlet.console](https://github.com/coverlet-coverage/coverlet) on a scratch copy of `lib/engine-tests`, merges them and reads the last Cobertura report.
- **Mutation** runs [Stryker.NET](https://stryker-mutator.io/) on a scratch copy of the engine sources. Stryker needs a VSTest project, so it drives the MSTest adapter `src/Core/test/Quietly.Tests/engine-case-tests`, which lists the runner's cases with `--list` and runs one per test with `--case`. The runner stays the single definition of the cases.

```powershell
pwsh -NoProfile -File scripts/Build-Workspace.ps1                                                   # the runner must be built and current
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1                                       # coverage only, about one minute
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Measure Mutation -Mutate '**/RecallOptions.cs'   # bounded mutation, partial
pwsh -NoProfile -File scripts/Measure-EngineQualification.ps1 -Measure Coverage,Mutation -Concurrency 4         # full campaign: ask first, hours
```

| Options | Behavior |
| --- | --- |
| `Measure` | `Coverage` (default), `Mutation`, or both, as an array or a comma list. Mutation never runs unless named. |
| `Mutate` | Stryker mutate globs, for example `**/RecallOptions.cs` or `!**/Cmdlets/**`. A bounded selection is reported as partial. Requires `Mutation`. |
| `Concurrency` | Stryker workers, 1 to 64, 2 by default. |
| `RunDirectory` | New or empty output directory; `artifacts/engine-qualification/<UTC stamp>` by default. |
| `ToolsDirectory` | Cache of the pinned tools; `.cache/engine-tools` by default. |
| `Offline` | Requires the pinned archives in the cache; a miss fails with `ProfilerOfflineCacheMiss` before any process. |
| `TimeoutSeconds` | Deadline of each coverage mode (capped at 3600) and of the whole mutation campaign, 60 to 7200, 7200 by default. A full campaign is split with `-Mutate`. |

The run directory receives `engine-qualification.json` (every figure, the per-file gaps, every undetected mutant, the copied source files and their SHA-256) and `report.md`, plus `coverage/<mode>/coverage.json|coverage.cobertura.xml` and `mutation/stryker/reports/mutation-report.json|html`. The script returns `LinePercent`, `BranchPercent`, `MutationScore`, `KilledPercent`, `Survivors`, `Partial`, `Failed`, `Json` and `Markdown`, and throws when a coverage mode or Stryker failed.

How each figure is counted:

| Figure | Counted as |
| --- | --- |
| Lines, branches | distinct source lines and branch conditions per file, from the Cobertura lines; generated sources under `obj/` are excluded |
| Stryker score | (Killed + Timeout) / (Killed + Timeout + Survived + NoCoverage) |
| Killed percent | Killed / (Killed + Timeout + Survived + NoCoverage + RuntimeError): the qualification blocks on timeouts and crashes |
| Compile errors, ignored | counted apart, never as kills; out-of-selection mutants are not counted at all |

Errors: `EngineCasesNotBuilt`, `EngineCasesSummaryMissing`, `EngineCasesSummaryMalformed`, `EngineCoverageReportMissing`, `CoberturaReportMalformed`, `EngineCaseAdapterMissing`, `StrykerReportMalformed`, `EngineMutateRequiresMutation`, `EngineRunDirectoryNotEmpty`, and the tool cache codes of [RunToolCache.psm1](lib/RunToolCache.md).

## Dependencies and side effects

Imports [EngineQualification.psm1](lib/EngineQualification.md). Downloads, on a cache miss, the pinned `coverlet.console` 10.1.1 and `dotnet-stryker` 5.2.0 archives from nuget.org into the tool cache, verified by SHA-256 before extraction; nothing is installed globally. Runs `dotnet` and `git` (read-only) through `Ci.Process.psm1`. Mutation runs `dotnet build` and `dotnet test` on the scratch copy only, which restores NuGet packages; the checkout's sources and binaries are never built, instrumented or mutated. Writes only into the run directory and the tool cache. `-WhatIf` returns before any import, download, process or write.

## Proposed CI wiring

Not wired yet: a proposal to review before a workflow change.

1. **Coverage on every PR that touches Core**: a job of the Core group in `companions-ci.yml`, after the shared build, on `ubuntu-latest` and `windows-latest`, running `Measure-EngineQualification.ps1 -Offline` with the tool cache restored by key `serard-lab-quietcli-engine-tools-<hash of RunToolCache.psm1>`. Upload `engine-qualification.json` and `report.md` as `serard-lab-quietcli-engine-coverage-<os>`. Platform branches (`OperatingSystem.IsWindows()`) need both reports: a later step can merge the two Cobertura files before the 100 % gate.
2. **Mutation in batches, like the script mutation**: a matrix of `-Measure Mutation -Mutate <globs>` jobs whose globs partition `src/Core/src/Quietly/engine/**/*.cs` by measured minutes (about 9,400 mutants at Standard level, about 1,000 of them compile errors). Each batch uploads its report as `serard-lab-quietcli-engine-mutation-<os>-<batch>`, and a final job merges the batches, refuses a missing one and applies the 100 % gate. Stryker's `--with-baseline` can later make a PR batch incremental.
3. **Gate**: report the figures first, without blocking, until the survivors and the known blind spots below are resolved; then make the jobs part of `QuietCli required CI`.

## Critical review and verdict

- Scope gap: coverage counts only what the C# runner reaches. The PowerShell Core suite drives the same assembly in-process and through the isolated engine process, so `Cmdlets/RecallCommands.cs`, `Cmdlets/WatchCommands.cs`, `EngineLifecycle.cs` and `ProcessChannels.cs` read as nearly uncovered here. Measuring them needs coverlet around the Core suite, a full companion campaign ([EngineQualification.psm1:184](../../scripts/lib/EngineQualification.psm1#L184)).
- Platform gap: one run measures one host. `ConPtyChannel.cs` and Unix-only branches need a Windows and a Linux run merged; the script does not merge hosts yet.
- Stryker.NET has no numeric literal mutator: it never produces mutants such as `1024L` to `1000L` that the hand-written catalogues (`Recall.Mutation.ps1`, `ConfigurationDelivery.Mutation.ps1`) do. Keep those catalogues until each of their mutants has a Stryker counterpart or a test that pins the value.
- Stryker's safe mode turns every mutant of a method into a compile error when one mutant breaks definite assignment (CS0165): `ConfigurationYaml.ReadAsync`, `ArgumentCommands.Parse` and `ConfigurationService.ValidateAsync` in the first run. They are blind spots, reported as `CompileError`, never as kills.
- The MTP runner of Stryker 5.2 is a preview; the adapter uses the stable VSTest runner ([EngineQualification.psm1:277](../../scripts/lib/EngineQualification.psm1#L277)).
- In a partial run a file counts only when Stryker selected one of its mutants that compiled, because Stryker reports compile errors for every file ([EngineQualification.psm1:343](../../scripts/lib/EngineQualification.psm1#L343)). A selected file whose every mutant failed to compile is therefore left out.
- A campaign longer than 7200 s, the limit of `Invoke-CiProcess`, must be split with `-Mutate`.

Tests: `test/scripts/unit/lib/EngineQualification.Tests.ps1` covers every function with doubles, including generated round trips of the command line, generated Cobertura and Stryker reports, and malformed-input fuzzing. `test/scripts/integration/entrypoints/Measure-EngineQualification.Tests.ps1` runs the entry point in a child process: `-WhatIf` writes nothing, a selection without mutation and an unknown measure fail before any write, an empty offline cache and a used run directory fail with their codes. No test runs the real tools: that is the measurement itself.

Verdict: a bounded, honest measurement with coded errors. It is development evidence for the measured scope, not qualification.

<!-- script-contract:begin -->
## Execution contract

Purpose: Measures the line and branch coverage (coverlet.console) and, on request, the mutation score (Stryker.NET) of the C# engine, and reports each one apart.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
