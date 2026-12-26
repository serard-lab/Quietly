# ScriptsWorker.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsWorker.psm1`](../../../scripts/lib/ScriptsWorker.psm1)
<!-- script-source:end -->

## Purpose and usage

Shared supervised launch for [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md) and [Invoke-ScriptsMutation.ps1](../Invoke-ScriptsMutation.md). `Invoke-QuietScriptsSupervisedWorker -ModulePath -WorkerFunction -RequestPath -RunDirectory -WorkspaceRoot [-Headless] -TimeoutSeconds` performs these steps:
1. Starts a hidden `pwsh -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand` that sets UTF-8 console output, imports `ModulePath` and calls `<WorkerFunction> -RequestPath <RequestPath>`. The worker's stdout and stderr go to `worker.stdout.log` and `worker.stderr.log`.
2. Opens the read-only `Watch-Tests.ps1` monitor on the run directory, in a visible `pwsh -NoProfile -File` window, unless `-Headless` is set.
3. Returns the summary saved by `Wait-WorkspaceWorker`, which streams the logs, enforces the deadline and records `Timeout` or `Crash` when the worker ends without a summary.

The launch options are built by private pure functions: `Get-QuietScriptsRunnerPath` (the `pwsh` of `$PSHOME`), `New-QuietScriptsWorkerStartOptions` and `New-QuietScriptsMonitorStartOptions`. Two private adapters isolate the platform (`Test-QuietScriptsWindowsHost`) and the start itself (`Start-QuietScriptsProcess`), so tests check the exact options on both platforms without starting anything. The mutation runner loads its own copy of this module, so the tests replace these adapters inside the imported module object, not with `Mock -ModuleName`. Every test that runs a real worker replaces `Start-QuietScriptsProcess` with a double that starts only the worker (`-EncodedCommand`) and records anything else: a mutant that opens the monitor of a headless run, or breaks the monitor options, can then never open a real window that outlives the test and keeps the run's files locked.

`Remove-QuietScriptsTemporaryDirectory -Path` deletes a run's temporary directory for both launchers when their run ends. It resets every file's attributes first, because `[IO.Directory]::Delete` refuses read-only files such as the git objects of test fixtures, and does nothing when the directory is missing.

`Get-QuietScriptsWorkerCommand -ModulePath -WorkerFunction -RequestPath` returns the worker's command line, `{FilePath, ArgumentList}`, which step 1 starts: the `pwsh` of `$PSHOME` and the encoded command, with single quotes doubled in both paths. `WorkerFunction` must be a plain command name. The Quietly launcher of [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md) runs the same command line through `Invoke-Quietly`.

Step 2 is exported on its own as `Start-QuietScriptsMonitor -RunDirectory`, which returns the monitor process: [ContainerScriptsTests.psm1](ContainerScriptsTests.md) opens it on the host directory of a container run. Step 1 is exported on its own as `Start-QuietScriptsWorkerProcess -ModulePath -WorkerFunction -RequestPath -StandardOutput -StandardError`, which returns the started process. [ScriptsTestShards.psm1](ScriptsTestShards.md) uses it to start one worker per test file or file part, each with its own logs.

## Dependencies and side effects

Imports Common (`ConvertTo-CiArgument`, `Wait-WorkspaceWorker`). It starts the worker and, unless headless, the monitor.

## Critical review and verdict

The supervisor decodes the logs as strict UTF-8. A worker that wrote in the OEM console code page, for example a localized error message, used to stop the supervisor, so the encoding is set in the worker command itself. The command is base64-encoded, so quotes and spaces in paths cannot change the argument vector. `WorkerFunction` is validated as a plain command name. Both callers' integration tests cover this library end to end; [`unit/lib/ScriptsWorker.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsWorker.Tests.ps1) checks the exact worker and monitor options on Windows and elsewhere, including the decoded command and its quoting, then that the monitor opens only without `-Headless`. It also starts a real worker through `Start-QuietScriptsWorkerProcess` and checks its UTF-8 log and name validation, and deletes a tree holding read-only and hidden files with `Remove-QuietScriptsTemporaryDirectory`, which ignores a missing directory. These option tests come first in the file, so a mutant that breaks the arguments fails in milliseconds instead of leaving a `pwsh` waiting for input.

<!-- script-contract:begin -->
## Execution contract

Purpose: Tells whether this process runs on Windows, where pwsh is pwsh.exe and a worker window can be hidden.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
