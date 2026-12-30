# Invoke-ScriptsMutation.psm1

<!-- script-source:begin -->
Source file: [`lib/Invoke-ScriptsMutation.psm1`](../../../scripts/lib/Invoke-ScriptsMutation.psm1)
<!-- script-source:end -->

Implements [Invoke-ScriptsMutation.ps1](../Invoke-ScriptsMutation.md) on top of [PSMutant](https://github.com/Fortigi/PSMutant). It exports the launcher `Invoke-QuietScriptInvokeScriptsMutation`, the worker body `Invoke-QuietScriptsMutationWorker` and `Resolve-QuietScriptsMutationWorkers`. Import defines the commands without running anything.

A worker writes an ISO 8601 start time before invoking PSMutant. Only `x`, `.` and `!` after a progress counter update the live counters and the `mutants.jsonl` journal. A report can seed the cache only after a complete `Success` or `Failed` run. The launcher compares hashes only when it restored an earlier report, and requires exact equality to identify an unchanged report.

## Purpose and usage

The launcher performs these steps in order:

1. Resolves the workspace root and the configuration path against the PowerShell location, reads and validates the configuration ([ScriptMutationConfig.psm1](ScriptMutationConfig.md)) and selects the `-Target` modules (`ScriptMutationTargetUnknown: <name>`). Rejects `-RefreshCache` with `-NoCache` or `-Resume` (`ScriptMutationCacheOptionsConflict`).
2. With `-Resume`, requires `<directory>/report.json` (`ScriptMutationResumeInvalid: <directory>`) and takes the seed of its `request.json` when `-Seed` is 0. Otherwise a seed of 0 is generated.
3. Resolves the worker count: `Resolve-QuietScriptsMutationWorkers` keeps a positive count, and turns 0 into the processors less one, at least one and at most four.
4. Refuses a visible monitor outside Windows, then prepares the pinned Pester and PSMutant with `Initialize-QuietTestTools` ([RunToolCache.psm1](RunToolCache.md)).
5. Creates the run directory (`TestRunDirectoryExists` when it exists) and the temporary directory of the run (`Get-QuietScriptsMutationTemporaryDirectory`): `<run>/tmp`, or on Unix, when that path is over 57 bytes, `/tmp/quietly-mutation-<first 16 hex of the SHA-256 of the run directory>`. PSMutant reaches its workers over named pipes, which on Unix are socket files in that directory, and a socket path holds at most 104 bytes on macOS and 108 on Linux; the pipe file name takes up to 46 of them.
6. Picks the cache slot: `<CacheDirectory>/<first 16 hex of the SHA-256 of the selected paths>`, none with `-NoCache` or `-Resume`. It fingerprints the `_inputs` files of each module (`Get-QuietScriptMutationInputsFingerprint`). Unless `-RefreshCache` is set, it copies the slot's `report.json` into the run when the slot's `inputs.json` matches those fingerprints (`restored`), and records the copy's hash; a mismatch is `stale`. A run with a cache slot is always incremental.
7. Writes the run's `psmutant.config.json` (`New-QuietScriptMutationRunConfig`) and `request.json`, then prints `Scripts mutation: modules=… workers=… seed=… cache=<state> run=…`.
8. On Windows, unless `-NoDefenderExclusion` is set, asks [Fix-WindowsDefender.psm1](Fix-WindowsDefender.md) to exclude `<run>/tmp` (stale exclusions of killed campaigns under the run's parent directory are removed first). It passes `-AllowElevationPrompt` on only when the campaign was given it, so an unelevated campaign asks for elevation only when told to. A refused or failed exclusion prints `Defender exclusion: not applied (<reason>)` and the campaign goes on.
9. Points its own `TEMP`, `TMP` and `TMPDIR` at the temporary directory, so the worker starts with them: on Unix, .NET reads the directory of its pipe sockets from `TMPDIR` once, when a process starts, and PSMutant's runspaces and workers must agree on it. Hands the worker to [ScriptsWorker.psm1](ScriptsWorker.md) with the timeout plus ten minutes, then restores the three variables. In a `finally` block it deletes the temporary directory with `Remove-QuietScriptsTemporaryDirectory`, while still excluded, then removes the exclusion. A failed deletion prints `Temporary directory: removal failed (<reason>); delete <path>`; a failed removal leaves the exclusion to the next campaign's stale cleanup.
10. Reads `report.json`. A report whose hash still equals the restored one was not written by this run: it is dropped and `Mutation report: PSMutant wrote none; the previous report restored from the cache is not judged` is printed.
11. Judges the report with `Get-QuietScriptsMutationOutcome`, or, without a report, the worker's `mutants.jsonl` with `Get-QuietScriptsMutationJournalOutcome` (a partial outcome that never passes), and writes `report.md` ([ScriptMutationReport.psm1](ScriptMutationReport.md)).
12. Saves the report and the fingerprints into the cache slot when the report has no `mode` and the worker state is `Success` or `Failed`.
13. Prints one `Mutation score:` line per file (`partial` instead of the score for a journal outcome), one `Survivor:` line per counted survivor (never a declared equivalent), the `Not covered:` (lines the tests never run, or a `param()` line alone), `Declared equivalent:` and `Reused:` counts, and one `Mutation gate:` line per failed condition.
14. Writes `result.json` (`SchemaVersion`, `State`, `Seed`, `Modules`, `Passed` and the outcome's `Reasons`, `Score`, `Total`, `Killed`, `Survived`, `TimedOut`, `Uncovered`, `Equivalent`, `Reused`, `Files`, `Survivors`, and `Expected`, the total PSMutant announced, set only for a journal outcome). It returns `{State, Passed, Seed, RunDirectory, Report, Markdown, Result, Score, Uncovered, Reused, Cache, Files, ExitCode}`. `Passed` needs the outcome passed and the state `Success`; `ExitCode` is 0 only then.

The worker performs these steps:

1. Writes a running `status.json`.
2. Points `TEMP`, `TMP` and `TMPDIR` at the request's temporary directory, clears `QUIETLY_SCRIPTS_ROOT`, and sets `QUIETLY_WORKSPACE_ROOT` and `QUIETLY_TEST_SEED`.
3. Imports the pinned Pester, then PSMutant, by path and globally, so PSMutant's own worker processes load the same Pester.
4. Runs `Invoke-PSMutation -ConfigFile <run>/psmutant.config.json -SourceRoot <workspace>`, with `-Incremental` and `-ResumeFrom` as the request says, and keeps the last result object that has an `ExitCode` (`ScriptMutationNoResult` without one). PSMutant's host lines pass through the worker, which writes them again to its log. Each progress line, `[index/total]` followed by `x` (killed, a timeout included), `.` (survived) or `!` (does not compile or load), adds one to the `Killed`, `Survived` or `Errors` counter of `status.json`, sets `Expected` to the total and rewrites the file, so the monitor shows the counters live. The same line appends its record (`Index`, `Total`, `Verdict`, `File`, `Line`, `Description`) to `<run>/mutants.jsonl` as one JSON line, UTF-8 without a byte order mark, so a worker stopped at any moment keeps every verdict before the stop.
5. Sets the state: `Success` for exit code 0, `Failed` otherwise with PSMutant's `FailureReason`, `Crash` when anything throws (a refused configuration, a red baseline). `status.json` counts killed mutants as `Passed` and survivors as `Failed`. Its final `Killed` and `Survived` are PSMutant's, verdicts reused from the cache included; `Errors` stays the live count, and `Expected` is PSMutant's total when no progress line came.
6. Writes the terminal `status.json` and `summary.json`.

## Dependencies and side effects

Imports ScriptMutationConfig, ScriptMutationReport, RunToolCache, WorkspaceJson, ReportPaths, ScriptsWorker and Fix-WindowsDefender. `Test-QuietScriptsMutationWindowsHost` is the platform adapter the tests replace. Its side effects are those listed for [Invoke-ScriptsMutation.ps1](../Invoke-ScriptsMutation.md).

## Critical review and verdict

- **A restored report is never judged.** If the worker dies before PSMutant writes, the restored report is still in the run directory. The hash check drops it, so a crash cannot pass on yesterday's verdicts.
- **A partial report never seeds the cache.** A `Partial` report has counts but no verdicts for the mutants it did not reach, so only a complete report is saved.
- **A stopped run keeps its verdicts.** PSMutant counts its deadline from the start of its loop, after the baseline, and the supervisor kills the worker ten minutes after the same deadline counted from its own start. With a long baseline the supervisor stops first and no report is written: `mutants.jsonl` then gives the verdicts judged so far and the survivors found, never a pass. The journal records what PSMutant printed, not its report: a resumed run journals only the mutants it ran again.
- **Undeclared inputs.** PSMutant's key covers each file, its tests and the scripts they run. The `_inputs` fingerprint covers what it cannot see. A missing `_inputs` entry would reuse a stale verdict.
- **Measured scaling.** The default of at most four workers comes from measurements on a 12-thread workstation: 186 s with 1 worker, 123 s with 4, 160 s with 8 and 181 s with 11, on 572 mutants. PSMutant dispatches and collects every mutant from one PowerShell scheduler, which caps throughput at about 4.5 mutants per second there.

Tests: `test/scripts/unit/lib/Invoke-ScriptsMutation.Tests.ps1` covers:

- the worker count;
- the configuration and request of a run;
- the cache slots and their states: `off`, `empty`, `restored`, `stale`, `refresh`;
- the restored report that is never judged, and the save matrix;
- the host lines and `result.json` of a passed, failed and crashed run;
- the journal: its records, the progress lines it ignores, and a stopped run judged from it;
- every rejection;
- the Defender exclusion, with doubles;
- `-Resume` with its seed;
- the worker with fake Pester and PSMutant modules.

`test/scripts/integration/entrypoints/Invoke-ScriptsMutation.Tests.ps1` runs the real PSMutant on a fixture workspace.

<!-- script-contract:begin -->
## Execution contract

Purpose: Tells whether this process runs on Windows (adapter replaced by test doubles).

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
