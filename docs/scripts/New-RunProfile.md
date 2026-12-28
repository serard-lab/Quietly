# New-RunProfile.ps1

<!-- script-source:begin -->
Source file: [`New-RunProfile.ps1`](../../scripts/New-RunProfile.ps1)
<!-- script-source:end -->

## Purpose

Creates a named, data-only "run profile" — a `<Name>.profile.psd1` file under `scripts/RunProfiles/` that binds a target script to a fixed set of default arguments (e.g. `coldstart-100` binds `Measure-ColdStart.ps1` to `Runs = 100`, `Warmup = 5`, etc.). This solves the problem of repeatable, named measurement/benchmark configurations without requiring every caller to remember and retype long argument lists. The resulting profile is later read and executed by `Invoke-RunProfile.ps1` (confirmed by `coldstart-100.profile.psd1`'s and `coldstart-1000.profile.psd1`'s own header comment: "Data only: parsed in restricted language mode, never executed", and by `Invoke-RunProfile.ps1` existing alongside it in `scripts/`). `test/scripts/integration/entrypoints/RunProfileEntryPoints.Tests.ps1` exercises it, and PSMutant mutates its library, `RunProfileStore.psm1`, against that library's unit tests.

## Usage

| Parameter | Type | Mandatory | Default |
|---|---|---|---|
| `Name` | `string` (positional 0) | Yes | — |
| `Script` | `string` (positional 1) | Yes | — |
| `Parameters` | `hashtable` | No | `@{}` |
| `Description` | `string` | No | `''` |
| `Directory` | `string` | No | (resolved by `Get-RunProfilePath`, presumably `scripts/RunProfiles`) |
| `ScriptDirectory` | `string` | No | (resolved by `Resolve-RunProfileTarget`, presumably `scripts/`) |
| `Force` | `switch` | No | off |
| `LogLevel` | `string` (`ValidateSet('Trace','Debug','Info','Warn','Error','Off')`) | No | `Info` |
| `LogPath` | `string` | No | none |

Supports `-WhatIf`/`-Confirm` (`SupportsShouldProcess`).

```powershell
./scripts/New-RunProfile.ps1 -Name coldstart-100 -Script Measure-ColdStart.ps1 -Parameters @{ Runs = 100; Warmup = 5 }
```

## Dependencies

- `using module ./lib/RunLog.psm1` (line 36) — structured logger (`New-RunLogger`, with `.Increment`, `.Debug`, `.Time`, `.Error`, `.Snapshot` members used at lines 54-78).
- `Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/RunProfileStore.psm1')), ([IO.Path]::Combine($PSScriptRoot,'lib/RunFormat.psm1'))` (line 52) — supplies `Assert-RunProfile`, `Resolve-RunProfileTarget`, `Assert-RunTargetParameters`, `Get-RunProfilePath`, `Write-RunProfile`, and `Format-RunCounters`.
- No external process is shelled out to; this script only manipulates in-memory data and writes one PowerShell data file to disk.
- Assumes the target `-Script` already exists under `-ScriptDirectory` and exposes a `param()` block whose parameter names are a superset of the keys in `-Parameters` (enforced by `Assert-RunTargetParameters`, line 62).

## Side effects

- Writes one new (or, with `-Force`, replaced) `<Name>.profile.psd1` file under the resolved profile directory (`Write-RunProfile`, line 65), gated by `$PSCmdlet.ShouldProcess` (line 64) — this correctly supports `-WhatIf`.
- No git, network, or process side effects.
- Logs structured counters/messages via `$logger`, optionally to `-LogPath` if supplied.

## Findings

- No correctness issues were found in the control flow: validation (`Assert-RunProfile`), target resolution, and parameter-shape validation (`Assert-RunTargetParameters`) all run and throw *before* the file-write step, and the file write itself is wrapped in `ShouldProcess` — a clean, safe order of operations.
- The `try/catch/finally` (lines 55-78) correctly increments both success and failure counters and always emits a `Format-RunCounters` trailer, which is a good observability pattern consistent with the repo's logging philosophy.
- DESIGN: this script has a fairly deep but reasonable separation of concerns — validation (`RunProfileStore.psm1`), formatting (`RunFormat.psm1`), and logging (`RunLog.psm1`) all live in separate modules rather than being inlined here, which is a good example of the SOLID/modular convention the repo requires; no violation found.
- Minor observation, not a defect: `$Parameters.get_Count()` (line 59) uses the explicit .NET accessor method rather than the more idiomatic PowerShell `$Parameters.Count`; functionally identical, purely a style quirk.
- Testability: `test/scripts/integration/entrypoints/RunProfileEntryPoints.Tests.ps1` runs the entry point in a child process: the written profile, `-WhatIf` and every rejection with its code. Its logic lives in `RunProfileStore.psm1`, which PSMutant mutates against its unit tests.
- No hardcoded paths/values that should be parameters were found — `Directory`, `ScriptDirectory`, and `LogPath` are all already exposed as optional parameters with sensible defaults delegated to the store module.

## Verdict

Fit for purpose as-is. This is one of the better-engineered scripts in the batch: validated inputs, `ShouldProcess`-gated writes, structured logging, and actual test + mutation coverage. No rework is required.

<!-- script-contract:begin -->
## Execution contract

Purpose: Creates a run profile: a data-only `<Name>.profile.psd1` binding a script to default arguments.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
