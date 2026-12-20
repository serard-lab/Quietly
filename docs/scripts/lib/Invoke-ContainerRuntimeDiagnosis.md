# Invoke-ContainerRuntimeDiagnosis.psm1

<!-- script-source:begin -->
Source file: [`lib/Invoke-ContainerRuntimeDiagnosis.psm1`](../../../scripts/lib/Invoke-ContainerRuntimeDiagnosis.psm1)
<!-- script-source:end -->

Implements [Invoke-ContainerRuntimeDiagnosis.ps1](../Invoke-ContainerRuntimeDiagnosis.md). Exports only "Invoke-QuietScriptInvokeContainerRuntimeDiagnosis". Imported without name checking; import defines the command without running the operation.

# Invoke-ContainerRuntimeDiagnosis.ps1

## Purpose

Diagnoses why a prepared Linux container image may be resolving the wrong .NET runtime root (e.g. which
`DOTNET_ROOT`/architecture the PowerShell host actually binds to) by running a default control plus one
or more explicit `-RuntimeRoots` overrides inside a single, uniquely labeled, networkless disposable
container, without pulling, rebuilding, installing, or changing any RID guard. It exists to answer "is
this image's runtime binding broken, and if so under which root?" as a read-only investigation tool,
separate from qualification (the file's own doc explicitly warns: "Success means the diagnostic
completed... which is never product qualification", lines 37–38). This script is both its own host-side
launcher and its own container-side worker (self-relaunching via `-Worker`, lines 67–85) — it is
referenced from `docs/README-container-runtime-diagnosis.md` and the dated audit
`docs/audits/2026-11-09-container-runtime-diagnosis.md`, but no other script in `scripts/` was found
invoking it by name via grep, indicating it is a standalone diagnostic tool run directly by a developer
when a runtime-identifier mismatch is suspected.

## Usage

Parameters:
- `-Image` (string, **mandatory**) — existing local image reference, resolved once to its immutable ID.
- `-ExpectedRuntimeIdentifier` (string, **mandatory**, `[ValidatePattern('\Alinux-(musl-)?(x64|arm64)\z')]`) — the portable Linux target.
- `-RuntimeRoots` (string[], optional, default `@('/usr/lib/dotnet','/usr/share/dotnet')`) — explicit Linux .NET roots compared against the image's unchanged default.
- `-ExpectedRuntimeMajor` (int, optional, `[ValidateRange(11,99)]`, default `11`) — required CLR major for the selected PowerShell host.
- `-WorkspaceRoot` (string, optional, default `(Split-Path $PSScriptRoot -Parent)`).
- `-RunDirectory` (string, optional) — new report directory; auto-generated under the shared temp report root when omitted.
- `-Headless` (switch, optional) — CI-only, no local Windows monitor window.
- `-Worker` (switch, optional, internal) — "internal background entry point; use the normal launcher locally" (per doc, line 54).

Example:
```powershell
./scripts/Invoke-ContainerRuntimeDiagnosis.ps1 -Image quietcli2-debian:local -ExpectedRuntimeIdentifier linux-x64
```

## Dependencies

- Imports `Common.psm1` (line 63); imports `lib/RuntimeDiagnosis.psm1` (line 64) for `Get-QuietRuntimeDiagnosis`.
- Launcher path: resolves `pwsh`/`pwsh.exe` via `$PSHOME` (line 75), relaunches the entry script `Invoke-ContainerRuntimeDiagnosis.ps1` (line 76) with `-Worker`, and optionally opens `Watch-Tests.ps1` as the visible monitor through `Start-QuietDiagnosisMonitor` (line 81).
- Worker path: native tool `podman` — `image inspect`, `create`, `cp`, `start`, `exec`, `rm` (via the local `Invoke-DiagnosisProcess` helper, lines 96–108, used throughout 79–124).
- Stages the probe with `Copy-QuietRuntimeProbeInputs` (`Probe-ContainerRuntime.ps1` and its library closure `lib/Probe-ContainerRuntime.psm1`, `lib/BinaryHeaders.psm1`, `lib/TextLines.psm1`, plus `lib/RuntimeDiagnosis.psm1`) and re-imports the staged copy of `RuntimeDiagnosis.psm1` (line 121) to analyse the staged evidence.
- Uses `Get-QuietRuntimeTargets $WorkspaceRoot` (line 65, 123) to validate `-ExpectedRuntimeIdentifier` and to enumerate native asset sources (`libe_sqlite3.so` per target RID, lines 123–126).
- Uses `Get-FileHash -Algorithm SHA256` extensively for asset/source provenance (lines 125, 130–131 via `Select-String`).

## Side effects

- Worker: writes `request.json`, `status.json`, `inputs.json`/`assets.json`, per-variant probe JSON files, `diagnosis.json`, `commands.json`, `summary.json` under `-RunDirectory` and its `inputs`/`assets` subfolders.
- Creates and (in `finally`) force-removes an owned, networkless, uniquely-labeled Podman container (`quietcli-runtime-<owner-prefix>`, lines 90, 133, 159).
- Launcher: starts the background self-relaunched worker process and, unless `-Headless`, a visible `Watch-Tests.ps1` monitor (lines 79–81).
- Throws `'RuntimeDiagnosisRunExists'` (line 72) if `-RunDirectory` already exists — refuses to overwrite a prior run's artifacts.
- Throws on the launcher side if the overall `Wait-WorkspaceWorker` summary state isn't `'Success'` (line 84); worker sets `$state.State='Failed'` and overwrites `$state.State` to `'Failed'`/re-marks cleanup `'Unconfirmed'` if container removal itself fails (line 159), which is a secondary failure mode worth noting (a successful diagnosis can be downgraded to `'Failed'` purely due to cleanup trouble, conflating diagnostic result with janitorial result).

## Findings

- DESIGN: line 159's `finally` block can overwrite a diagnosis that completed successfully (`$state.State='Success'` set at line 156) with `'Failed'` purely because the owned container could not be removed afterward (`if($state.Cleanup -eq 'Unconfirmed'){$state.State='Failed';...}`). This conflates "did the diagnosis produce a valid result" with "did cleanup succeed" into a single status field — a caller checking `$summary.State.State -ne 'Success'` cannot distinguish "the diagnosis itself failed" from "the diagnosis succeeded but a container leaked." A separate `Cleanup` status (which does already exist, line 159 sets `$state.Cleanup`) being surfaced independently in the launcher's returned object (it already is, `Cleanup=$summary.State.Cleanup` at line 83) partially mitigates this, but the overwritten top-level `State` still loses information.
- Input validation: `-RuntimeRoots` entries go through the private `Assert-QuietDiagnosisRuntimeRoots` (absolute paths of `[A-Za-z0-9_./-]` without `..`, anchored with `\A…\z`). This defends against path injection into the container environment variables. The worker applies the same check again to the roots it reads from `request.json`, which lies outside the launcher's validated parameters.
- Self-relaunch pattern (worker invoking `$PSCommandPath` with `-Worker`, line 76) is a slightly unusual design versus the sibling scripts' convention of a separate `*Worker.ps1` file (e.g. `Invoke-ContainerColdStart.ps1` + `Invoke-ContainerColdStartWorker.ps1`). This is DRY in the sense of not needing two files, but is a DESIGN inconsistency with the rest of this script family's naming/splitting convention, and makes `-Worker` an easily-misused parameter if a caller passes it directly (the doc explicitly warns "use the normal launcher locally", but nothing in code prevents direct `-Worker` use outside a container, i.e. it is not fenced to only run meaningfully inside the container context).
- Fixed findings:
  - The worker ended with `exit 1` inside a module function. That terminates the host of any in-process caller and made the failure path untestable. It now throws `RuntimeDiagnosisWorkerFailed: <State>; <RunDirectory>`, which still ends the `-File` worker with exit code 1.
  - The image Id was validated twice. The redundant second check was removed, and the remaining one uses `\A…\z`.
  - `-ExpectedRuntimeIdentifier` and the runtime-root patterns used `^…$`, which accepts a trailing newline. Only the exact catalogue check caught that case. Both patterns are now anchored with `\A…\z`, in the library and in the entry point.
  - A relative `-RunDirectory` was checked with `Test-Path`, which resolves against the PowerShell location, but created with `CreateDirectory`, which resolves against the process directory. It is now made absolute first.
  - `#requires` stood inside the function body; it now heads the module.
  - The monitor launch moved into the private `Start-QuietDiagnosisMonitor`, which returns the monitor process and its reopening command. Off Windows a local run is refused before that call, so the helper is tested directly on every platform.
  - The staging path for `podman cp` converts the platform directory separator to `/` instead of a hard-coded `\`. A Linux path containing a backslash, legal in a file name, is no longer rewritten.
- Tests: [`unit/lib/Invoke-ContainerRuntimeDiagnosis.Tests.ps1`](../../../test/scripts/unit/lib/Invoke-ContainerRuntimeDiagnosis.Tests.ps1) runs the launcher and the worker in-process. Doubles replace `podman` (`Invoke-CiProcess`), the catalogue, probe staging, the decision and process start/wait. The tests check:
  - the exact podman sequence, owner label and per-architecture runtime variables;
  - the request, inputs, assets, commands, status and summary reports;
  - the diagnostic bounds of 20 lines and 2000 characters;
  - variant failures, crash paths with and without a container, and cleanup failures;
  - the preview target, parameter validation and the monitor launch, through the launcher on Windows and through `Start-QuietDiagnosisMonitor` on every platform.

  The `ContainerRuntimeDiagnosisRun` mutation target (Break 100) runs against these tests on Windows and Linux; the Windows-only branches are declared per platform. A real image run remains the separate evidence of the dated audit.
- Correct, consistent use of `[Console]`/async-free direct JSON write via `Write-WorkspaceJson`/`Get-Content -Encoding utf8` throughout — matches the repo's UTF-8 convention.
- Monitor convention: `Start-QuietDiagnosisMonitor` uses `Start-Process $Runner -WindowStyle Normal` for the visible monitor and guards non-Windows+non-headless at line 68, consistent with `AGENTS.md`.

## Verdict

Fit for purpose as a careful, narrowly-scoped diagnostic tool with good path-injection defenses; the main improvement is decoupling the cleanup-failure path (line 159) from the diagnosis's own success/failure state so a successful diagnosis is never masked as `'Failed'` purely due to a leaked container.

<!-- script-contract:begin -->
## Execution contract

Purpose: Accepts only absolute Linux paths of letters, digits, '_', '.', '/' and '-', without '..'; throws DiagnosticRuntimeRootInvalid otherwise.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/Invoke-ContainerRuntimeDiagnosis.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
