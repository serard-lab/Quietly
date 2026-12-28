# Common.psm1

<!-- script-source:begin -->
Source file: [`lib/Common.psm1`](../../../scripts/lib/Common.psm1)
<!-- script-source:end -->

## Worker monitoring

`Get-QuietWorkspacePollTime` supplies the UTC clock used for the supervision deadline and job updates. The worker reports remote jobs immediately and then at ten-second intervals. The supervisor times out once the deadline has passed. A missing status is expected during startup. An unreadable status produces a verbose diagnostic when checking whether a monitor should reopen.

## Library boundary

Located at `scripts/lib/Common.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Assert-QuietPtyPublications','Assert-QuietRuntimePublication','ConvertFrom-QuietEnvLiteral','ConvertTo-CiArgument','ConvertTo-QuietByteCount','Get-QuietBinaryInputs','Get-QuietElfHeader','Get-QuietEnvValue','Get-QuietManifestDigest','Get-QuietPeMachine','Get-QuietProjectAssembly','Get-QuietReadyToRunTargets','Get-QuietReportRoot','Get-QuietRuntimeTargets','Get-QuietSourceFiles','Get-QuietWorkspaceBuildProjects','Get-QuietWorkspaceBuildSelection','Get-QuietWorkspaceDotNetHost','Get-QuietWorkspaceIdentity','Get-QuietWorkspacePackages','Get-QuietWorkspaceProjects','Get-QuietWorkspaceSuiteNames','Get-QuietWorkspaceSuiteSelection','Get-QuietWorkspaceTestSuites','Invoke-CiProcess','Invoke-WorkspaceNative','New-QuietWorkspaceSuiteParameter','Read-QuietEnvText','Read-QuietRepositoryValue','Resolve-QuietVirtEngine','Set-QuietEnvValue','Start-CiProcess','Stop-WorkspaceWorker','Test-QuietBuildManifest','Test-QuietReadyToRunImage','Wait-WorkspaceWorker','Write-QuietBuildManifest','Write-WorkspaceFailureDiagnostics','Write-WorkspaceJson'
```


`Write-WorkspaceFailureDiagnostics -Summary $summary -RunDirectory $run` prints the saved terminal
state and at most eight failed companion cases, each capped at 2048 characters. It emits no pipeline
objects and starts no process. Full evidence remains in the selected run directory.

## Purpose

`Resolve-QuietVirtEngine -WorkspaceRoot $root [-ContainerRuntime docker|podman] [-Available]`
uses the explicit selection, then `QUIET_CONTAINER_RUNTIME` from the selected checkout's `.env`,
then Get-Command discovery: Podman before Docker on Windows and Linux.
Invalid, empty or duplicate assignments fail explicitly. A configured engine never silently falls
back to another one. Available
also verifies an explicit engine exists as an application. It starts no daemon, performs no network
operation and makes no health claim. When the result is Podman, it loads
[ContainerConfiguration.psm1](ContainerConfiguration.md) and calls `Use-QuietContainerMachine`: a
`machine` named in `.container.yaml` or `.container.local.yaml` must exist and run (never started
here), and its connection goes to `CONTAINER_CONNECTION` for every `podman` child of the process.
Container launchers resolve once and forward the engine;
image PlanOnly remains offline and does not require discovery. `test/scripts/unit/lib/Common.Tests.ps1`
covers availability and explicit selection, the preference, configuration precedence and invalid configuration. See the
[environment contract](../../ci/environment.md) for deterministic Local/GitHub initialization.

The shared orchestration facade re-exports its explicit dependencies and owns runtime selection, byte-count parsing, worker supervision and bounded failure reporting. WorkspaceJson owns the atomic JSON writer; SourceIdentity owns source/build identity and re-exports BinaryHeaders. ReportPaths, Ci.Process, RuntimeTargets and EnvFile are imported explicitly. Business operations run only through invoked functions, and callers retain their preview and ownership obligations.

## Usage

A function library; no script-level params.

| Function | Key parameters |
|---|---|
| `Invoke-WorkspaceNative` | `FilePath`, `Arguments`, `WorkingDirectory`, `TimeoutSeconds` (`ValidateRange(1,3600)`, default 600), `LogPath` (optional) |
| `Write-WorkspaceJson` | `Path`, `Value` |
| `Wait-WorkspaceWorker` | `Worker` (`Diagnostics.Process`), `RunDirectory`, `WorkspaceRoot`, `Runner`, `Monitor` (`Diagnostics.Process`), `TimeoutSeconds`, `ShowRemoteJobs` (switch) |
| `ConvertTo-QuietByteCount` | `Size` (`string`, mandatory) — a bare integer (bytes), or a number with a decimal (`KB`/`MB`/`GB`/`TB`, powers of 1000) or binary (`KiB`/`MiB`/`GiB`/`TiB`, powers of 1024) unit suffix, case-insensitive, optional whitespace before the unit |

```powershell
. ./scripts/Common.psm1
Invoke-WorkspaceNative dotnet @('build', $csproj, '-c', 'Release') $WorkspaceRoot -LogPath (Join-Path $run 'build.log')
ConvertTo-QuietByteCount '500KB'   # 500000
ConvertTo-QuietByteCount '1 MiB'   # 1048576
```

## Dependencies

The Core test companion imported this library in its private module scope. Loading it only in a
worker's script scope does not make the helpers available to functions defined in that module.
The companion's clean-process import regression checks helper source paths and prevents accidental
helper exports; CI test execution remains independent of workstation profile initialization.

- imported `ReportPaths.ps1`, `Ci.Process.ps1`, `SourceIdentity.ps1`, `RuntimeTargets.ps1` and `EnvFile.ps1`.
- Shells out indirectly through `Invoke-CiProcess` (from `Ci.Process.ps1`).
- `Wait-WorkspaceWorker` directly references a fixed sibling script path, `[IO.Path]::Combine(<scripts>, 'Watch-Tests.ps1')`, and reuses `ConvertTo-CiArgument` (also from `Ci.Process.ps1`) to rebuild a monitor-restart command line. It pauses between polls through the private adapter `Wait-QuietWorkspacePoll` (500 ms), which tests replace.

## Side effects

- `Invoke-WorkspaceNative` optionally creates and appends to a UTF-8 log file without a byte order mark, flushed line by line, in addition to echoing every line to the console.
- `Write-WorkspaceJson` creates missing destination directories, then writes UTF-8 without a BOM through a sibling temp file and an atomic rename, with a bounded Windows sharing-violation retry loop. Temporary-file cleanup covers write and rename failures. Callers own the operation's WhatIf/Confirm guard; imported this library creates no directories.
- `Wait-WorkspaceWorker` can `Start-Process` a new monitor window (`pwsh -NoProfile -File Watch-Tests.ps1`) up to 3 times, stops the owned worker process tree with `Kill($true)` and waits for it after the supervision loop (a no-op for a worker that already exited; effective on timeout or after exhausted monitor restarts), and always writes `summary.json`/`status.json` for a worker that ends abnormally.

## Findings

- Good: `Write-WorkspaceJson`'s write-temp-then-atomic-rename-with-retry pattern, now in `WorkspaceJson.psm1` (lines 37-53 of that module), is a genuinely careful implementation — it retries only on the three specific Windows sharing-violation HRESULT codes (5, 32, 33; line 48), only on Windows, re-checking the target still exists before each retry, and always deletes the temp file in a `finally` (line 53) even on an unretryable failure.
- DESIGN: `Wait-WorkspaceWorker`'s monitor-restart check (lines 223-232) reads `status.json` off disk and inline-hardcodes the terminal-state vocabulary `'Success','Failed','Crash','Timeout','Cancelled'` (line 226) — the exact set `AGENTS.md`'s "Test runs" policy defines. If that vocabulary is ever extended, this is one of potentially several places across the scripts folder carrying the identical literal array rather than one shared constant.
- DESIGN: the crash fallback fills a missing or empty identity field from one table that still names a specific project, `Project='Quietly.Tests'` with `Task='Companion tests'`. (The former no-status path used a second label, `Core.PoSh + Git.PoSh`; both paths now share the one table and differ only by the saved counters.) A caller supervising another worker gets this identity in its crash report unless its worker wrote a correctly-identified `status.json` before dying. The label is display-only (the monitor title), but a generic supervisor should take it from its caller.
- The comment "Preserve valid monitor identity even if a faulty worker replaced its status with a progress DTO" documents a real, previously-hit failure mode; only empty fields are filled, so a recorded identity is kept.
- Testability: `test/scripts/unit/lib/WorkspaceJson.Tests.ps1` checks missing-parent creation, Unicode content written and replaced, relative paths, a parent path that is a regular file (refused, left intact), temporary-file cleanup and the Windows sharing-violation retries. `test/scripts/integration/entrypoints/Select-GitHubCiMatrix.Tests.ps1` runs the real matrix selector for Core, Git, Vagrant and All with stubbed image adapters, including WhatIf.
- `ConvertTo-QuietByteCount` is pure and stateless (no filesystem/process access), so it is covered directly by `test/scripts/unit/lib/Common.Tests.ps1` (each of the eight units, a bare integer, zero, case and whitespace, the exact `QuietByteCountInvalid: <value>` message and an empty value rejected at binding). Its pattern admits only the eight units and its `switch` compares case-insensitively, so it neither upper-cases the unit nor carries an unreachable default branch.
- `Common.Tests.ps1` also runs `Invoke-WorkspaceNative` on a real `pwsh` tool with the console captured: echoed and counted lines, the appended log (directory created, no byte order mark, each line readable by the tool itself while it still runs, file released; stdout and stderr are drained concurrently, so only the order within one stream is fixed), the last ten non-blank diagnostics truncated past 1024 characters (exactly 1024 kept whole), the failure message with and without a log, and the deadline. `Resolve-QuietVirtEngine` checks that an explicit engine wins over the dotenv key and that `podman` is accepted from it, and that an explicit or discovered Podman, never Docker, goes through a doubled `Use-QuietContainerMachine` whose failure stops the resolution. `Wait-WorkspaceWorker` is tested with real worker processes and doubles for `Write-Host`, `Start-Process` and the poll: the crash summary with its default identity and ISO times, a saved status whose recorded identity is kept and whose empty fields are filled (one more failure, unconfirmed container cleanup), a saved summary returned untouched, the four-line tail while the worker runs and the six-line tail after it ended (blank lines skipped), the report lines printed as they are and nothing else, remote jobs only with `-ShowRemoteJobs` (no blank case line, no status file), a running monitor left alone, a closed one reopened with `-NoProfile` and its own error log unless the terminal status and summary both exist (each of the five terminal states; an unreadable status reopens it and is reported in the verbose stream, a missing one reopens it silently), three restarts at most before the whole worker tree is stopped, and the deadline stopping the tree and overriding a saved summary. `Write-WorkspaceFailureDiagnostics` keeps a 2048-character case message whole and truncates one more, and reads a summary without suites, or a suite without cases, as holding no failed case. `Stop-WorkspaceWorker` is tested against a real owned stand-in worker: every terminal state left untouched, the saved cancellation (status, summary, default and explicit reason, round-trip UTC time) and the stop of the whole tree, `-WhatIf` and its exact message, the 30-second start-time tolerance (exactly 30 seconds accepted), a worker launched with forward-slash paths, a workspace recorded in capitals and a worker whose process name reads `PWSH` (both still owned, since Windows ignores their case), and each ownership refusal (workspace, start time either way, run directory, script, a non-pwsh process). Its platform check goes through the private adapter `Test-QuietWorkspaceWindowsHost`, so the refusal outside Windows is tested on every host. The six functions defined here form the `Common` mutation target (Break 100), which CI runs on Linux and on Windows; its two declared equivalents are the clock comparisons of the first job summary (`-le`) and of the deadline (`-gt`), whose equality to the exact tick cannot be observed.

## Verdict

Solid, carefully-written infrastructure that the whole folder depends on, now fully mutation-tested. The remaining smell is `Wait-WorkspaceWorker`'s fixed Core.Tests project identity in its crash fallback: a "common" worker supervisor should take the label from its caller rather than assume which project it supervises.

## Live administrative reporting

Invoke-WorkspaceNative prints operation progress and a terminal outcome/line summary. Wait-WorkspaceWorker streams bounded tails of the owned stdout/stderr logs through ReportStreaming.ps1, colors their test marks when it writes to a terminal (`Test-QuietWorkspaceColorOutput`), and ends with the saved terminal state. The lines carry no prefix, and a silent worker prints nothing; with `-ShowRemoteJobs` the saved job counts are printed every ten seconds. No objective announcement is printed when this library is loaded. Diagnostic activity is distinct from test counters and never enables product event collection.

## Explicit local cancellation

Stop-WorkspaceWorker -WorkspaceRoot <root> -RunDirectory <printed-run-directory> verifies the recorded workspace, pwsh PID, worker script, run path and process creation time before stopping that owned Windows process tree. ShouldProcess protects cancellation; WhatIf leaves the worker and reports unchanged. It saves Cancelled evidence before termination so the read-only monitor closes normally. Status timestamps are read as ISO strings to avoid culture-dependent PID ownership checks. A cancelled run never qualifies a delivery; existing logs and fixtures remain available.

<!-- script-contract:begin -->
## Execution contract

Purpose: Resolves an explicit engine, checkout dotenv configuration, then Podman before Docker on every host.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

Read-only property projections use script blocks so metadata remains available during WhatIf; mutating operations retain their existing operation guards.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
