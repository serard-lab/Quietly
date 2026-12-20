# Monitor.Time.psm1

<!-- script-source:begin -->
Source file: [`lib/Monitor.Time.psm1`](../../../scripts/lib/Monitor.Time.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/Monitor.Time.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/Monitor.Time.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'ConvertTo-QuietMonitorTimestamp','Get-QuietMonitorDuration'
```


## Purpose

Provides culture-independent elapsed-time computation and formatting for QuietCli2's read-only monitoring windows, so that a run's displayed duration (`1s`, `2m5s`, `1h5m`) is identical regardless of the terminal's current culture (French, English, etc.) and regardless of whether the timestamp came from a live `[DateTimeOffset]`, a `[DateTime]`, or a persisted ISO-8601 string read back out of a run's `status.json`. It is the business logic behind the `Duration`-style columns that the repo's UI conventions (AGENTS.md "Terminal UI" section) require, and is imported directly by `scripts/lib/Watch-Tests.psm1` (line 10) to compute how long a watched test run has been active, and is asserted by `test/scripts/unit/lib/Monitor.Time.Tests.ps1`, which measures a November run under the `fr-FR` and `en-US` cultures from a `[DateTimeOffset]`, a UTC `[DateTime]`, an ISO string and JSON-decoded values.

## Usage

Exported functions (plain imported script; no module manifest, no `Export-ModuleMember`):
- `ConvertTo-QuietMonitorTimestamp($Value)` — Mandatory, untyped. Passes through `[DateTimeOffset]` unchanged, wraps a `[DateTime]` in `[DateTimeOffset]::new(...)`, otherwise parses `[string]$Value` with `InvariantCulture` and `RoundtripKind`.
- `Get-QuietMonitorDuration` — `-StartedUtc` (Mandatory, untyped — accepts the three forms above), `-FinishedUtc` (optional, untyped; when `$null`/empty, the run is treated as still active), `-Now` (`[DateTimeOffset]`, default `[DateTimeOffset]::UtcNow`, injectable for deterministic tests). Returns a compact string: `"{h}h{m}m"` if ≥ 1 hour, `"{m}m{s}s"` if ≥ 1 minute, else `"{s}s"`.

Example:
```powershell
. ./scripts/Monitor.Time.psm1
Get-QuietMonitorDuration -StartedUtc '2026-11-04T20:00:00Z' -FinishedUtc '2026-11-04T20:02:05Z'   # '2m5s'
Get-QuietMonitorDuration -StartedUtc $status.StartedUtc -Now ([DateTimeOffset]::UtcNow)            # live/active run
```

## Dependencies

- No imports, no external tools; pure `[DateTimeOffset]`/`[Math]` logic over base class library types.
- Implicit contract: callers (e.g. `Watch-Tests.ps1`) supply `$StartedUtc`/`$FinishedUtc` values that originate from a run's persisted JSON status (parsed with `ConvertFrom-Json`, which yields plain `[string]` properties) or from live `[DateTimeOffset]` values — this module must handle both, and does.

## Side effects

- None; purely computational, no filesystem/process/network interaction.

## Findings

- No bug found: the culture-independence goal is correctly achieved by always parsing with `[Globalization.CultureInfo]::InvariantCulture` (line 12) regardless of `[Globalization.CultureInfo]::CurrentCulture`, and the dedicated tests (`test/scripts/unit/lib/Monitor.Time.Tests.ps1`, lines 16-24 and 42) explicitly exercise this under `fr-FR` and `en-US`, which is exactly the right kind of targeted regression test for a culture bug class.
- CONVENTION, fixed: the file declares `#requires -Version 7.7` and sets strict mode, like every sibling; [Test-PowerShellStrictness.ps1](../Test-PowerShellStrictness.md) checks both.
- DESIGN: `Get-QuietMonitorDuration`'s active-run branch (line 27) checks `$null -ne $FinishedUtc -and ![string]::IsNullOrEmpty([string]$FinishedUtc)` — casting an arbitrary `$FinishedUtc` to `[string]` before the empty check is slightly unusual (it would coerce a non-string, non-null, non-DateTime/DateTimeOffset value, e.g. an empty array, into some string representation rather than rejecting it outright), but in practice the only values ever passed are `$null`, empty string, `[DateTime]`, or `[DateTimeOffset]`, so this is a latent looseness rather than an observed bug.
- CONVENTION, fixed: the French file-header comment is gone; every comment in the file is in English.
- Testability: the one existing test is solid (covers both cultures, both single-value and `Now`-based duration calculation, and JSON round-trip of ISO timestamps), but there is no test for the hour-formatting branch (`≥ 3600` seconds, line 29) or for malformed/unparseable `$StartedUtc` strings (which would currently bubble up as an unhandled `[FormatException]` from `[DateTimeOffset]::Parse`, with no guard or friendlier error message) — a missing-coverage gap for the boundary and failure paths.

## Verdict

Correct and appropriately tested for its primary culture-independence goal. Both convention fixes are done; the untested hour branch and malformed timestamps remain open.

<!-- script-contract:begin -->
## Execution contract

Purpose: Preserves typed timestamps and parses persisted ISO timestamps using invariant culture.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
