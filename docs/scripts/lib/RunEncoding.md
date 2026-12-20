# RunEncoding.psm1 (lib)

<!-- script-source:begin -->
Source file: [`lib/RunEncoding.psm1`](../../../scripts/lib/RunEncoding.psm1)
<!-- script-source:end -->

## Purpose

Centralizes the single text-encoding policy for the run-profile tooling, with two deliberately distinct contracts documented at the top of the file (lines 7–12): files on disk are always strict UTF-8 without BOM with LF line endings (no silent replacement of malformed bytes), while the console/process boundary encoding is a separate, explicit, configurable choice (`utf-8` or `oem`) because a mismatch there must be a deliberate decision, not a hardcoded default. It solves the "which encoding wins" ambiguity that otherwise causes mojibake or silently-corrupted profile files across different terminal code pages. It underlies every other `lib/*.psm1` file that touches text: `RunLog.psm1` imports it directly (`Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunEncoding.psm1'))`, that file's line 14) for its `FileLogSink`, and `RunProfileStore.psm1`/`RunProfiler.psm1` are plausible further consumers given the shared `lib/` naming convention (not individually confirmed by direct grep in this review).

## Usage

Exported functions (`Export-ModuleMember`, line 99): `Read-RunTextFile`, `Write-RunTextFile`, `Add-RunTextLine`, `ConvertTo-RunLf`, `Resolve-RunConsoleEncoding`, `Set-RunConsoleEncoding`.

Key signatures:
- `Read-RunTextFile -Path <string>` — reads strictly as UTF-8 (`[Text.UTF8Encoding]::new($false, $true)`, line 17 — the second `$true` enables throw-on-invalid-bytes); throws rather than substituting replacement characters on malformed input.
- `Write-RunTextFile -Path <string> -Text <string>` — writes UTF-8 without BOM, normalizing all line endings to LF first via `ConvertTo-RunLf`.
- `Add-RunTextLine -Path <string> -Line <string>` — appends one LF-terminated line, UTF-8 without BOM.
- `ConvertTo-RunLf -Text <string>` — normalizes CRLF and lone CR to LF.
- `Resolve-RunConsoleEncoding -Name <string>` — maps `'utf-8'` or `'oem'` (case-insensitive) to an `[Text.Encoding]`; throws `RunConsoleEncodingUnknown` for anything else.
- `Set-RunConsoleEncoding -Name <string>` — applies the resolved encoding to `[Console]::OutputEncoding` and `$global:OutputEncoding` (affecting how native command output is decoded) and returns it.

Example:
```powershell
Import-Module ./scripts/lib/RunEncoding.psm1
Set-RunConsoleEncoding -Name 'utf-8'
Write-RunTextFile -Path './profile.json' -Text $json
```

## Dependencies

- No dot-sourcing or `Import-Module` of other repository files — purely built on `[Text.UTF8Encoding]`, `[IO.File]`, `[Console]`, and `[Globalization.CultureInfo]`.
- No external tool or network dependency.

## Side effects

- `Write-RunTextFile`/`Add-RunTextLine` mutate the target file on disk (full overwrite or append, respectively).
- `Set-RunConsoleEncoding` mutates process-global state: `[Console]::OutputEncoding` and `$global:OutputEncoding` — this affects every subsequent native-command pipe decode in the current session, which is process-wide and persists until changed again or the process exits.

## Findings

- No bug found: both module-level encoding fields (`$script:Utf8Strict`, `$script:Utf8Writer`, lines 17–18) are correctly configured as BOM-less, and the strict reader's `throwOnInvalidBytes: $true` second constructor argument is exactly what the module's own doc comment promises ("malformed bytes are an error, never replacement characters").
- DESIGN: `$script:Utf8Strict` and `$script:Utf8Writer` are constructed identically (both `[Text.UTF8Encoding]::new($false, $true)`, lines 17–18) — there is no functional difference between them, so having two separately named script-scoped fields for the same configuration is a very minor duplication (two names, one concept) rather than a real issue; a single `$script:Utf8` would be equally correct and slightly clearer about intent (reader vs. writer use is already expressed by which functions use which field, not by the encoding itself differing).
- CONVENTION: Exemplary use of the async-then-block pattern throughout — `[IO.File]::ReadAllTextAsync(...).GetAwaiter().GetResult()` (line 27), `[IO.File]::WriteAllTextAsync(...).GetAwaiter().GetResult()` (line 51), `[IO.File]::AppendAllTextAsync(...).GetAwaiter().GetResult()` (line 64) — this file is the model implementation of AGENTS.md's "even in sync PowerShell use `.GetAwaiter().GetResult()`" rule, and other files in this review (e.g. `DevelopmentWorkstation.psm1`'s `Invoke-WebRequest` call) could be held to this same standard.
- Testability: `test/scripts/unit/lib/RunEncoding.Tests.ps1` tests the module directly. PSMutant mutates the module against those tests (`test/scripts/psmutant.config.json`).
- No input validation gap found: `Resolve-RunConsoleEncoding`'s final `throw`, after its `switch`, correctly rejects any unrecognized name rather than silently falling back to a guessed encoding (line 81).

## Verdict

This module is a clean, well-isolated, convention-compliant encoding policy with no bugs found; it is in fact the best example in this review of the repository's own async-I/O and UTF-8 rules being followed to the letter, so no rework is needed.

<!-- script-contract:begin -->
## Execution contract

Purpose: Single text-encoding policy of the run-profile tooling.

Boundary: **Library**. Preview API: **Unclassified**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
