# Invoke-ScriptsMutation.ps1

<!-- script-source:begin -->
Source file: [`Invoke-ScriptsMutation.ps1`](../../scripts/Invoke-ScriptsMutation.ps1)
<!-- script-source:end -->

## Purpose and usage

Mutation testing of the `scripts/lib` modules with [PSMutant](https://github.com/Fortigi/PSMutant) 0.10.1 (MIT). PSMutant changes one operator, literal or condition of a module at a time (a mutant), then runs the unit tests of that module against it. A mutant that no test detects survives. Every module listed in [`test/scripts/psmutant.config.json`](../../test/scripts/psmutant.config.json) must score 100 % with no survivor: kill each survivor with a test, or declare it equivalent with its proof.

The unit and integration tests themselves are run by [Invoke-ScriptsTests.ps1](Invoke-ScriptsTests.md). Mutation judges those tests; it does not replace them.

```powershell
./scripts/Initialize-TestTools.ps1 -Tool pester,psmutant      # pinned Pester and PSMutant, once
./scripts/Invoke-ScriptsMutation.ps1                          # every module, visible monitor
./scripts/Invoke-ScriptsMutation.ps1 -Target RunLog,RunFormat # two modules (a CI batch)
./scripts/Invoke-ScriptsMutation.ps1 -Headless -Offline -Target A,B -CacheDirectory ./.cache/script-mutation   # CI batch
./scripts/Invoke-ScriptsMutation.ps1 -NoCache                 # every mutant runs, the cache is untouched
./scripts/Invoke-ScriptsMutation.ps1 -RefreshCache            # every mutant runs, the new report is saved
./scripts/Invoke-ScriptsMutation.ps1 -Resume <run>            # continue a run stopped at its deadline
```

| Options | Behavior |
| --- | --- |
| `Target` | Module base names, as a list or one comma-separated string. An unknown name fails with `ScriptMutationTargetUnknown: <name>`. Every module of the configuration when omitted. |
| `Workers` | PSMutant workers, each a `pwsh` process with its own sandbox copy of `scripts/` and `test/scripts/`. `0` (default) is the processors less one, at most four. One run dispatches every mutant from a single scheduler: measured on four modules (572 mutants), 1 worker took 186 s, 4 took 123 s, 8 took 160 s and 11 took 181 s. A larger campaign is split into batches (`-Target`) run side by side, as CI does. |
| `Seed` | Test seed (`QUIETLY_TEST_SEED`) of the baseline and of every mutant run, so property and fuzz tests see the same cases each time. Generated when omitted, printed and recorded in `request.json` and `result.json`. |
| `Headless` | No monitor (CI). A visible monitor requires Windows. |
| `RunDirectory` | New run directory, resolved against the current PowerShell location; an existing one is rejected with `TestRunDirectoryExists`. Defaults under the `scripts-mutation` report root. |
| `TimeoutSeconds` | Deadline of PSMutant's mutant loop (`runTimeoutSeconds`), default 3600, range 60–86400. At the deadline PSMutant writes a report in mode `Partial`; `-Resume` continues it. PSMutant counts the deadline from the start of its loop, after the baseline, while the supervisor kills the worker ten minutes after the deadline counted from its start: a long baseline lets the supervisor stop first, without a report, and the run is then judged from `mutants.jsonl` (see Gate). |
| `WorkspaceRoot`, `ConfigPath` | Repository root (PSMutant's source root) and configuration, default `<WorkspaceRoot>/test/scripts/psmutant.config.json`. |
| `Offline` | Requires the pinned tools to be cached already. |
| `ToolsDirectory` | Cache of the pinned tools, default `<WorkspaceRoot>/.cache/test-tools`. |
| `CacheDirectory` | Cache of the previous reports, one slot per selection of modules, default `<WorkspaceRoot>/.cache/script-mutation` (ignored by Git). |
| `NoCache` | Runs PSMutant without `-Incremental`: every mutant runs, and the cache is neither read nor written. |
| `RefreshCache` | Does not restore the previous report, so every mutant runs, but saves the new one. Rejected with `NoCache` or `Resume` (`ScriptMutationCacheOptionsConflict`). |
| `NoDefenderExclusion` | Keeps Microsoft Defender scanning `<run>/tmp`. Otherwise, on Windows, that directory is excluded while the campaign lasts, through an elevated guardian outside the campaign's process tree: started directly in an elevated session, through one elevation prompt with `-AllowElevationPrompt`, not at all in any other unelevated run. |
| `AllowElevationPrompt` | Lets an unelevated campaign ask for administrator rights, through one Windows elevation prompt, for that exclusion. Without it a campaign never asks for elevation, with or without a monitor. It changes nothing in an elevated session, with `-NoDefenderExclusion` or outside Windows. |
| `Resume` | Earlier run directory whose `report.json` PSMutant continues (`-ResumeFrom`). Its seed is kept unless `-Seed` is given; the cache is not read. A directory without a report fails with `ScriptMutationResumeInvalid: <directory>`. |

### Configuration

[`test/scripts/psmutant.config.json`](../../test/scripts/psmutant.config.json) is PSMutant's own configuration, validated by [ScriptMutationConfig.psm1](lib/ScriptMutationConfig.md) before anything runs:

- `mutate`: the modules, as `scripts/lib/<Name>.psm1`; `tests`: the unit test files of each, under `test/scripts/unit/`.
- The order of a module's `tests` is the order in which each of its mutants runs them, and the run of a mutant stops at the first test that fails. PSMutant chooses the tests of a mutant by its module, never by its function or its line: every mutant of the module starts with the first file. So list the fastest files first, and keep the tests that start a child process in files of their own, listed last. [ScriptsTestWorkers.psm1](lib/ScriptsTestWorkers.md) has four test files for that reason: the tests that start a `pwsh` took 78 % of the time of the single file they came from and stood in the middle of it, before the tests of 44 % of the mutants. When a module holds parts that do not need each other's tests, split the module as well: a mutant then runs the tests of its own part only, and CI deals the parts to different batches. [Invoke-ScriptsTests.psm1](lib/Invoke-ScriptsTests.md) became five libraries for that reason, after its batch passed its time limit with 375 of 604 mutants judged.
- `operators`: all 14 PSMutant operators. `coveredLinesOnly`: `true`, so a mutant on a line that the module's tests never run is counted as not covered, not as a survivor; the coverage campaign of [Invoke-ScriptsTests.ps1](Invoke-ScriptsTests.md) judges those lines. Pester counts no command on a `param()` line. PSMutant covers an argument of `[Parameter()]` or `[CmdletBinding()]` through the body of its function, but a default or a validation attribute only when a command starts on the same line. So a function whose `param()` holds one writes the first statement of its body on that line, as [Invoke-ScriptsTests.psm1](../../scripts/lib/Invoke-ScriptsTests.psm1) does: PSMutant then judges those mutants as soon as a test runs the function. On a `param()` line alone they are counted as not covered and judged by neither campaign, which is still the case of most modules. A default that no test can tell from its absence is removed, not declared equivalent, when another mutant of the line has the same description.
- `sandboxSubtrees`: `scripts`, `test/scripts` and `.wsl`, the trees copied into each sandbox. `.wsl` holds the WSL templates that `Podman.psm1` reads beside the scripts by default. A test reads any other checkout file, such as a workflow, a Core resource or a tool cache, from the workspace that `Get-QuietTestWorkspaceRoot` returns, so its path does not depend on where the sandbox copied it. `thresholds.break`: 100.
- `equivalents`: `"<file>:<function>:<description>": "<proof>"`, one entry per equivalent mutant (the description as the report writes it, for example `-ceq -> -eq`), with a proof of at least 20 characters. PSMutant reports an entry that no longer matches a mutant as stale, which fails the gate.
- `_minutes`, `_inputs`, `_windows`: metadata of this repository, ignored by PSMutant. `_minutes` is the duration hint (1–999) of a long module, which balances the CI batches. `_inputs` lists globs of the files outside `scripts` and `test/scripts` that a module's tests read, such as `build/**`: PSMutant's incremental key does not cover them. `_windows` lists the modules that CI mutates on Windows as well as on Linux, because some of their lines run on Windows only: a Linux run counts the mutants of these lines as not covered. A declared equivalent holds for both hosts. If only one host covers its line, the declaration is stale on the other and fails that gate: kill such a mutant with a test that simulates the platform (`Invoke-QuietTestAsPlatform`), or rewrite the code.

An equivalent can also be documented just above the affected source line. Use the exact description from the report and explain why the result is unchanged.

```powershell
# PSMutant-Equivalent: $false -> $true: This instance only decodes bytes. The preamble setting affects encoding only.
$decoder = [Text.UTF8Encoding]::new($false,$true)
```

Each comment must identify one mutation on the next code line. Stack comments for distinct mutations on that line. If two descriptions collide, split the code so each declaration is unambiguous. Keep a single declaration per mutation, either inline or in the configuration.

Since 0.10 PSMutant judges the arguments of `[Parameter()]` and `[CmdletBinding()]`, so the name of a parameter set and a position are mutants. How each one is settled:

| Mutant | Settled by |
| --- | --- |
| `ParameterSetName='X' -> ''` on an optional parameter, which then belongs to every set | a test that gives the parameter with a parameter of another set and expects `-ErrorId 'AmbiguousParameterSet,<function>'` |
| `DefaultParameterSetName='X' -> ''` when set `X` has a mandatory parameter | a test that names no set and expects `-ErrorId 'MissingMandatoryParameter,<function>'`; without the default the call is ambiguous. The test workers and PSMutant's are not interactive, so nothing prompts |
| `DefaultParameterSetName='X' -> ''` when set `X` has no mandatory parameter and every other set has one | an equivalence comment: PowerShell still binds a call that names no set to `X`, the only set whose mandatory parameters are all bound |
| a `Position` moved to a value that changes the order of the unnamed arguments | a test that calls the function with unnamed arguments |
| a `Position` moved to a value that keeps that order, or that no unnamed argument reaches | an equivalence comment |

### Gate

The run passes when PSMutant's report is complete and every selected module has zero survivors, and the worker state is `Success`. [ScriptMutationReport.psm1](lib/ScriptMutationReport.md) judges the report and lists every failed condition in `result.json`, `report.md` and the `Mutation gate:` lines: a `Partial` or `Changed` mode, a module with survivors, a file outside the selection, stale equivalents, runtime errors. The survivors decide, not the score: since 0.10 PSMutant scores 100 only when every scored mutant was killed, and 99.9 at most otherwise. PSMutant counts a timed-out mutant as killed.

Every `Survivor:` line and every entry under `## Survivors` is a mutant that fails the gate, so a passed run has none. PSMutant's own `report.json` and worker log also show the declared equivalents as survived. The run only counts those, in `Declared equivalent: <n>`. `Not covered: <n>` counts the mutants on lines that the module's tests never run, and those of a default or a validation on a `param()` line alone. They are not scored; PSMutant's `report.json` lists each one under `uncoveredMutants`. The coverage campaign judges the lines that the tests never run. Nothing judges a `param()` line alone: see [Configuration](#configuration).

The worker appends the verdict of each mutant to `mutants.jsonl` as PSMutant prints it: one JSON line with `Index`, `Total`, `Verdict` (`Killed`, a timeout included, `Survived` or `Error`), `File` (the file name only), `Line` and `Description`. When PSMutant writes no report, because the supervisor stopped the worker or the worker died, `result.json` and `report.md` judge that journal instead of losing the run: the module rows count the mutants judged before the stop and show `partial` instead of a score, each survivor keeps its file, line and description, a survivor declared equivalent (in the configuration or above its line) is left out as PSMutant leaves it out, and `Expected` holds the total PSMutant announced. Such an outcome never passes: its reasons name the missing report and the stop, then the modules with survivors. A journal never seeds the cache.

### Cache

PSMutant's `-Incremental` keys each file by its content, its tests and the scripts they run, and reuses the verdicts of a file whose key did not change. It reads the previous report from the run directory, so the driver keeps one previous report per selection in `<CacheDirectory>/<16 hex>/report.json`:

- `restored`: the previous report of the selection is copied into the run before PSMutant starts.
- `stale`: a file that `_inputs` names changed, appeared or disappeared since that report, which PSMutant's key cannot see: every mutant runs.
- `empty`, `refresh`, `off`: no previous report, a `-RefreshCache` run, a `-NoCache` or `-Resume` run.

Every cached run is incremental, because PSMutant records the keys only in an incremental run. Only a complete report (no mode, worker state `Success` or `Failed`) is saved back. A run that ends without writing its own report never judges the restored one.

```mermaid
flowchart LR
    E[Invoke-ScriptsMutation.ps1] --> C[Read and validate psmutant.config.json, select modules]
    C --> T[Initialize-QuietTestTools: pinned Pester and PSMutant]
    T --> K{Previous report of this selection, same _inputs?}
    K -- yes --> R[Copy it into the run]
    K -- no --> W
    R --> W[Supervised worker: Invoke-PSMutation -Incremental]
    W --> J[ScriptMutationReport: judge report.json, or mutants.jsonl without one]
    J --> O[result.json, report.md, host lines]
    O --> S{Complete report?}
    S -- yes --> V[Save it into the cache slot]
```

## Dependencies and side effects

Delegates to [Invoke-ScriptsMutation.psm1](lib/Invoke-ScriptsMutation.md), which uses [ScriptMutationConfig.psm1](lib/ScriptMutationConfig.md), [ScriptMutationReport.psm1](lib/ScriptMutationReport.md), [ScriptsWorker.psm1](lib/ScriptsWorker.md), [RunToolCache.psm1](lib/RunToolCache.md) and [Fix-WindowsDefender.psm1](lib/Fix-WindowsDefender.md).

Side effects:

- prepares or downloads the pinned Pester 6.3.0 and PSMutant 0.10.1 into the tools cache, each checked against its SHA-256;
- creates the run directory with `psmutant.config.json` (the configuration of this run: the selected modules, `workers`, `reportPath`, `runTimeoutSeconds`, without the `_` keys), `request.json`, `status.json`, `summary.json`, `mutants.jsonl` (the verdict of each judged mutant), PSMutant's `report.json`, the judged `result.json` and `report.md`, and the worker's `worker.stdout.log` and `worker.stderr.log`;
- creates `<run>/tmp`, the `TEMP`, `TMP` and `TMPDIR` of the worker, of PSMutant's worker processes and of every test run, so PSMutant's sandboxes and Pester's `TestDrive` stay there. On Unix, when that path is over 57 bytes, it uses `/tmp/quietly-mutation-<16 hex digits of the run directory>` instead: PSMutant's pipes are socket files there, and a longer directory would exceed the socket path limit. The worker starts with these variables already set, since .NET on Unix reads the socket directory once, when a process starts;
- on Windows, unless `-NoDefenderExclusion` is set, excludes `<run>/tmp` from Defender for the campaign: directly in an elevated session, and through one Windows elevation prompt only when `-AllowElevationPrompt` is given. Any other unelevated campaign never prompts and goes without the exclusion;
- deletes the temporary directory in a `finally` block, then removes the exclusion, whatever the outcome. A refused exclusion or a failed deletion or removal is reported and the campaign goes on;
- starts the hidden worker, the visible monitor unless `-Headless` is set, and PSMutant's own worker processes;
- reads and writes the cache slot of the selection, unless `-NoCache` or `-Resume` is set.

`-WhatIf` returns before any validation, tool preparation, directory, Defender change or process. Nothing is staged, committed or published.

## Critical review and verdict

- **Isolation.** PSMutant writes each mutant into a sandbox copy. The worker clears `QUIETLY_SCRIPTS_ROOT`, so the tests resolve `scripts/` next to themselves, in the sandbox, and `QUIETLY_WORKSPACE_ROOT` points at the repository for the other files they read.
- **Unit tests only.** A module's `tests` are its unit tests. Integration tests start child processes from the repository's `scripts/`, so they would never see the mutant.
- **Baseline first.** PSMutant runs the unmutated tests first and stops when they fail (`Baseline suite is not green`): the worker records a `Crash`, and no report is judged.
- **Undeclared inputs.** A unit test that reads a repository file outside `scripts/` and `test/scripts/` must have it in `_inputs`, otherwise an edit of that file would reuse stale verdicts.
- **Entry points.** PSMutant mutates the `scripts/lib` modules only. Entry points stay thin and delegate to a module.
- **Measured scaling.** The default of four workers comes from the measurements above, on a 12-thread workstation; four concurrent runs of two workers took longer (142 s) than one run of four, because the slowest module bounds them.

Tests: `test/scripts/unit/lib/Invoke-ScriptsMutation.Tests.ps1` (worker count, configuration and request, cache slots and states, the restored report never judged, the save matrix, host lines, `result.json`, the journal of a stopped run, rejections, Defender, resume, and the worker with fake Pester and PSMutant modules). `test/scripts/integration/entrypoints/Invoke-ScriptsMutation.Tests.ps1` runs the entry point with the real PSMutant on a fixture workspace: a strong test kills every mutant and a weak one leaves survivors, the cache restores, goes stale and refreshes, a red baseline crashes without a report, and a run stopped at its deadline resumes to a complete report.

<!-- script-contract:begin -->
## Execution contract

Purpose: Mutation testing of the scripts/lib modules with PSMutant: each mutant runs the module's unit tests in a sandbox copy, and every module must score 100 %.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
