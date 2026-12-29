# ScriptsTestEngine.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsTestEngine.psm1`](../../../scripts/lib/ScriptsTestEngine.psm1)
<!-- script-source:end -->

## Purpose and usage

Lets a script test run of [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) dogfood Quietly when it can. Import defines the commands without running anything.

- `Resolve-QuietScriptsTestEngine -WorkspaceRoot` returns `{Manifest, Reason}`. `Manifest` is the full path of this checkout's Core manifest, `src/Core/src/Quietly/Quietly.psd1`, when every output its `BuildProjects` declare passes `Test-QuietBuildManifest`. A missing, stale or modified build gives a null `Manifest` and the reason, such as `CoreManifestMissing`: it never fails by itself. The launcher of [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md) decides from `-Quietly` whether the run goes on without the engine.
- `Invoke-QuietScriptsTestQuietLauncher -RequestPath` runs one work item of a parallel run through the engine. The parallel worker of [ScriptsTestWorkers.psm1](ScriptsTestWorkers.md) starts it, instead of the single-process worker, for each item when the request names an `EngineManifest`. It imports that engine, then runs `Invoke-QuietScriptsTestWorker` of ScriptsTestWorkers in a child `pwsh` through `Invoke-Quietly`, with the command line of [`Get-QuietScriptsWorkerCommand`](ScriptsWorker.md) and the run's own time limit (`TimeoutSeconds` of the request), so the engine never stops an item that the run still waits for. Each standard output line of the child goes through `Add-QuietScriptsTestLiveLine` on a relay state (`New-QuietScriptsTestRelayState`, both of [ScriptsTestShards.psm1](ScriptsTestShards.md)): only the `Tests expected: <n>` announcement and one `[<mark>][<block> > <test>] <duration>` line per test reach the item's `output.log`. Standard error lines go to its standard error. The child saves the item's report and status as it does without a launcher. When the engine cannot run the child, or its outcome is not `Success`, the reason goes to standard error, and to `status.json` when the child saved neither a report nor an error of its own.

## Dependencies and side effects

Imports WorkspaceJson (`Write-WorkspaceJson`), SourceIdentity (`Test-QuietBuildManifest`), ScriptsWorker and ScriptsTestShards. `Resolve-QuietScriptsTestEngine` only reads. The launcher imports the Core engine globally into its own process, starts a child `pwsh`, and may write the item's `status.json`.

## Critical review and verdict

The launcher names the worker's library by path, `ScriptsTestWorkers.psm1` beside it, and does not import it: the worker runs in the child. The library therefore does not depend on ScriptsTestWorkers at import, and ScriptsTestWorkers names this one by path in the same way, so neither loads the other.

The outcome is compared with `Success` and the stream with `stdout` in exact case: the engine writes both in one case only, and the comparison of the stream is declared equivalent for that reason.

[`unit/lib/ScriptsTestEngine.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsTestEngine.Tests.ps1) covers the resolution over fixture checkouts (current outputs, a stale output, no manifest) with `Test-QuietBuildManifest` as a double. It runs the launcher in the test process with a fake engine module that records the call: the relayed lines, the standard error lines, the exact command line and options, an outcome other than `Success`, an engine that cannot load, an unreadable request, and what is kept or saved in `status.json`. No test starts a process. The library is the `ScriptsTestEngine` mutation target (Break 100).

<!-- script-contract:begin -->
## Execution contract

Purpose: Finds the Quietly Core engine of this checkout that a run can dogfood: {Manifest, Reason}.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
