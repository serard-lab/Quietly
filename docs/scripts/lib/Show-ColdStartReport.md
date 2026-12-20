# Show-ColdStartReport.psm1

<!-- script-source:begin -->
Source file: [`lib/Show-ColdStartReport.psm1`](../../../scripts/lib/Show-ColdStartReport.psm1)
<!-- script-source:end -->

Implements [Show-ColdStartReport.ps1](../Show-ColdStartReport.md). Exports only "Invoke-QuietScriptShowColdStartReport". Imported without name checking; import defines the command without running the operation.

# Show-ColdStartReport.ps1


## Current hosted-path measurement

The hosted-path field follows scripts/lib/RunColdStart.psm1 and the module Protocol.ps1: actual CLR/RID slot when selected, otherwise portable IL, with unused RID children excluded. Whole-module bytes and compressed-package bytes remain separate measurements. The RunProfiles benchmark properties and real A/A smoke validate these fields; a format or size change does not establish a speedup.

## Purpose

Renders one existing `Measure-ColdStart.ps1`/`Invoke-ColdStartGate.ps1` JSON cold-start A/B report (summary verdicts per phase, plus on-disk/hosted/package footprint sizes) as console tables, without rerunning any measurement. By default it picks the most recently written `ab-*.json` under `-ArtifactsDirectory`. It solves the problem of inspecting a single, specific cold-start comparison (e.g. "baseline" vs. "readytorun") in human-readable form after a gate has already run. It is invoked by the GitHub Actions workflow `.github/workflows/quietcli2-readytorun.yml` (lines 86 and 215, the latter pointed at a container's copied-back report directory) and mentioned as a standalone, rerunnable tool in `docs/README-readytorun_profiling.md` (line 153).

## Usage

| Parameter | Type | Mandatory | Default |
|---|---|---|---|
| `Path` | `string` | No | none — when omitted, the newest file matching `-Pattern` under `-ArtifactsDirectory` is used |
| `ArtifactsDirectory` | `string` | No | `artifacts/coldstart` (relative to the script's parent directory) |
| `Pattern` | `string` (`ValidateNotNullOrEmpty`) | No | `'ab-*.json'` |

```powershell
./scripts/Show-ColdStartReport.ps1

./scripts/Show-ColdStartReport.ps1 -Path artifacts/coldstart/ab-coldstart-100-readytorun-20261108T095226Z.json
```

## Dependencies

- `Import-Module ([IO.Path]::Combine($PSScriptRoot,'RunLog.psm1'))` (line 2) — same as its sibling `Show-ColdStartMatrixReport.ps1`, this import appears unused in the module (no logger is instantiated or called anywhere in this file).
- `Import-Module ([IO.Path]::Combine(([IO.Path]::GetDirectoryName($PSScriptRoot)),"lib/$module.psm1"))` for `RunEncoding` and `RunFormat` (line 37) — supplies `Read-RunTextFile` (line 56), `Format-RunTable` (lines 73, 83), `Format-RunDuration` (line 70), and `Format-RunDataSize` (lines 78-80).
- No external process is invoked.
- Assumes the same on-disk report schema as `Show-ColdStartMatrixReport.ps1`: `Parameters.BaselineLabel`/`CandidateLabel`, `Environment.MachineName`/`PowerShell`/`Clr`/`RuntimeIdentifier`, `Summary.<Phase>.Baseline/Candidate/Difference.{Median,Low,High}.Verdict`, and `Footprint.{Baseline,Candidate}{,Hosted,Package}Bytes` plus the precomputed `Difference...` fields.

## Side effects

- None beyond console output. Purely read-only: locates/reads one JSON file and prints formatted tables; no files are created, modified, or deleted.

## Findings

- `Get-LatestColdStartReport` (lines 39-53) correctly throws a specific, named error (`"ColdStartReportNotFound: no file matching '$Pattern' under $Directory"`, line 51) rather than silently returning nothing when no report exists — good fail-fast behavior for a script meant to be run interactively or in CI logs where a clear error beats a confusing empty table.
- DESIGN: identical to its sibling file, `RunLog.psm1` (line 2) is imported but never used in this module — the same unused-import smell noted in `Show-ColdStartMatrixReport.ps1`. Likely both files were derived from a shared template.
- The footprint-table caption (line 82) builds a long, conditional, string-concatenated sentence inline (checking `$null -eq $footprint.BaselineHostedBytes` and `$null -eq $footprint.BaselinePackageBytes` to adjust wording) — functionally correct and genuinely useful (it tells the reader *why* a column might read `-`), but the logic is dense enough (a single very long line) that a future schema change to `Footprint` is more likely to be overlooked when editing this caption than if the three conditional clauses were split into named local variables first. A readability improvement, not a defect.
- No input validation issue: `-Path`, when supplied, is passed through `[IO.Path]::GetFullPath` (line 55) but is not checked for existence before `Read-RunTextFile` is called — if the path doesn't exist, the resulting error will come from whatever `Read-RunTextFile` throws (not reviewed as part of this file), rather than from a clear, named error at this call site the way the no-`-Path` branch (`Get-LatestColdStartReport`) provides. Minor inconsistency in error-message quality between the two input modes, not a bug.
- Fixed (2026-12-12): a relative `-Path` was resolved with `[IO.Path]::GetFullPath($Path)`, i.e. against the process working directory, not the PowerShell location. Running `Show-ColdStartReport.ps1 -Path ab-x.json` after `Set-Location` read the wrong file or failed. It now resolves against `$PWD`.
- Tests: `test/scripts/unit/lib/Show-ColdStartReport.Tests.ps1` renders synthetic reports with a `Format-RunTable` double. It asserts the identity lines, every summary and footprint row (computed through the real `Format-RunDuration`/`Format-RunDataSize`), the captions for reports predating the hosted and package measurements, newest-report selection by pattern, the flat search, and the default directory named in `ColdStartReportNotFound`. The `ColdStartReportView` mutation target holds the command to `Break = 100`.

## Verdict

Fit for purpose; the fail-fast "no report found" error and its clear phase/footprint tables make this a solid interactive/CI tool. The remaining cleanups are the unused `RunLog` import and a named error for an explicit `-Path` that does not exist.

Shared helper imports reuse loaded modules and preserve caller command visibility across repeated invocations.

<!-- script-contract:begin -->
## Execution contract

Purpose: Renders an existing Measure-ColdStart.ps1 / Invoke-ColdStartGate.ps1 JSON report as console tables.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
