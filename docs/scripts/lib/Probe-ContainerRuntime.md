# Probe-ContainerRuntime.psm1

<!-- script-source:begin -->
Source file: [`lib/Probe-ContainerRuntime.psm1`](../../../scripts/lib/Probe-ContainerRuntime.psm1)
<!-- script-source:end -->

Implements [Probe-ContainerRuntime.ps1](../Probe-ContainerRuntime.md). Exports only "Invoke-QuietScriptProbeContainerRuntime"; the functions below are private. Imported without name checking; import defines the command without running the operation.

# Probe-ContainerRuntime.ps1

## Purpose

Runs *inside* an owned, networkless Linux diagnostic container (never on the host) to collect host/runtime identity (libc family, ELF machine type, framework version, `DOTNET_ROOT*` variables) and to explicitly load exactly one checksum-verified `libe_sqlite3.so` asset, without ever initializing the product's database or engine. It solves the problem of diagnosing SQLite/.NET native-interop mismatches (musl vs glibc, wrong architecture) across container base images, independently of the product's own startup path. It is invoked exclusively by `Invoke-ContainerRuntimeDiagnosis.ps1`, which stages this entry point with its library closure into the container and runs it with `<runtime> exec ... pwsh -NoProfile -File /diagnostic/Probe-ContainerRuntime.ps1 ...`.

## Usage

| Parameter | Type | Mandatory | Default |
|---|---|---|---|
| `OutputPath` | `string` | Yes | — |
| `AssetsRoot` | `string` | Yes | — |
| `ExpectedRuntimeIdentifier` | `string` (`ValidatePattern('^linux-(musl-)?(x64|arm64)$')`) | Yes | — |

```powershell
pwsh -NoProfile -File /diagnostic/Probe-ContainerRuntime.ps1 `
    -OutputPath /diagnostic/Default.json `
    -AssetsRoot /diagnostic/assets `
    -ExpectedRuntimeIdentifier linux-x64
```

## Dependencies

- Imports only its two sibling libraries, [BinaryHeaders](BinaryHeaders.md) (`Get-QuietElfHeader`) and [TextLines](TextLines.md) (`ConvertTo-QuietLfText`). [`Copy-QuietRuntimeProbeInputs`](RuntimeDiagnosis.md) stages exactly this import closure next to the entry point in `/diagnostic`; a unit test parses the staged files and fails if one imports a library that is not staged.
- Uses `[Runtime.InteropServices.NativeLibrary]::Load`/`GetExport`/`Free` in `Get-QuietNativeExportString` to load the candidate `libe_sqlite3.so` and call its `sqlite3_libversion` export through a `Cdecl` delegate built with `Add-Type` — the one place that touches unmanaged code.
- Reads `/proc/self/maps` and `/etc/os-release` through `Read-QuietRuntimeHostLines`; a missing file fails the probe, which is intended since its only caller runs it inside Linux containers.
- Reads `assets.json` from `-AssetsRoot`, written by the caller with the expected per-RID SHA-256, and expects `<AssetsRoot>/<Rid>/libe_sqlite3.so` beside it.

Private functions, each with one responsibility:

| Function | Role |
|---|---|
| `Read-QuietRuntimeHostLines` | Reads one host identity file as UTF-8 lines. |
| `Get-QuietRuntimeLibc` | Classifies the mapped C library from the maps pathname field (sixth field, spaces kept, ` (deleted)` removed): `Musl` when a musl loader/library is mapped, `Gnu` for `libc.so.6`, otherwise `Unknown`. |
| `ConvertFrom-QuietOsRelease` | Keeps `ID` and `VERSION_ID` (case-sensitive keys, enclosing quotes trimmed, last assignment wins). |
| `New-QuietRuntimeProbeReport` | Builds the `Identity` phase from the runtime, the host ELF header and the two parsers. |
| `Save-QuietRuntimeProbe` | Writes the report as UTF-8 JSON without BOM, LF endings, one final newline. |
| `Get-QuietNativeExportString` | Loads a library, calls one no-argument string export, always frees the handle. |
| `Invoke-QuietRuntimeNativeProbe` | RID validation, presence, inventory hash, ELF machine and libc family checks, then the load; returns `InvalidRid`, `Missing`, `IntegrityFailure`, `SkippedIncompatibleHost`, `Success` or `Failed`. |

## Side effects

- Writes `OutputPath` once per phase (`Identity`, `RawNativeLoad`, `ExpectedNativeLoad`, `Complete`), each time before the next native load, so a crash during a load still leaves the last phase on disk.
- Loads and frees one native library per compatible, verified asset. Nothing stays loaded.
- No network access, no git, no writes outside `OutputPath`.

## Findings

- Fixed: the staged guest inputs did not hold the probe's import closure. The probe imported `RuntimeTargets.psm1`, which imports `WorkspaceLayout.psm1`, a file the staging step never copied, so the import failed inside the container. The probe now imports `BinaryHeaders.psm1` directly, where `Get-QuietElfHeader` moved, and the staged set is exactly the closure.
- Fixed: the libc classification took the last whitespace token of each maps line, so a replaced glibc (` (deleted)`) was reported as the path `(deleted)` with libc `Unknown`, and a pathname with spaces was cut. It now reads the pathname field.
- `os-release` keys are matched case-sensitively, as the format specifies; a lower-case `id=` line is ignored.
- RID validation (lower-case start, `[a-z0-9_.-]`, no `..`) precedes any path built from the RID; `ExpectedRuntimeIdentifier` is also constrained by `ValidatePattern`.
- Trust boundary: the hash check is only as strong as the caller's `assets.json`, which must come from a trusted build artifact, never user input.
- Tests: [`unit/lib/Probe-ContainerRuntime.Tests.ps1`](../../../test/scripts/unit/lib/Probe-ContainerRuntime.Tests.ps1) runs on every platform. The parsers and the native-probe decisions use synthetic ELF headers and a doubled loader. The orchestration runs with doubled host files and a doubled host ELF header, and checks that each phase is on disk before its load. The loader is exercised with a real host export (`GetCommandLineA` of kernel32 on Windows, `gnu_get_libc_version` on glibc) and, when the Core runtime resources are restored, with the real SQLite library, whose copy must be deletable afterwards on Windows (proof that it was freed). A Linux-only case runs the unmodified probe against the real host. The `ContainerRuntimeProbe` mutation target requires `Break = 100`.

## Verdict

Fit for its narrow diagnostic role. Parsing, decisions, loading and orchestration are separate and testable without a Linux container; the phase-sequenced writes and the hash-gated native load are kept. The successful SQLite load inside a real container remains covered by the container diagnosis itself.

## Line endings

Its JSON output is normalized to LF through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, instead of a local `Replace` chain. `ConvertTo-Json` escapes CR inside strings, so the written bytes are unchanged.

<!-- script-contract:begin -->
## Execution contract

Purpose: Collects Linux host identity and explicitly loads verified SQLite assets inside an owned diagnostic container.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
