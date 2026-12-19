# Show-ColdStartMatrixReport.psm1

<!-- script-source:begin -->
Source file: [`lib/Show-ColdStartMatrixReport.psm1`](../../../scripts/lib/Show-ColdStartMatrixReport.psm1)
<!-- script-source:end -->

Implements [Show-ColdStartMatrixReport.ps1](../Show-ColdStartMatrixReport.md). Exports only "Invoke-QuietScriptShowColdStartMatrixReport". Imported without name checking; import defines the command without running the operation.

# Show-ColdStartMatrixReport.ps1

Directory lookup errors stop the report. An existing report that cannot be read is identified in the summary table.

## Purpose

Renders every cold-start A/B measurement found on disk — both local Windows runs (`artifacts/coldstart/ab-*.json`) and containerized runs (`artifacts/coldstart-containers/<run>/guest/ab-*.json`) — as one combined console table, without rerunning any measurement. It solves the problem of getting a single, at-a-glance view across every historical and cross-platform cold-start A/B result that has accumulated on disk, rather than having to open each JSON report individually with `Show-ColdStartReport.ps1`. Per its own `.DESCRIPTION` (lines 8-13), it is explicitly designed to be repeatable "any time after `Invoke-ColdStartMatrix.ps1` (or any individual gate)." It is invoked at the end of `Invoke-ColdStartMatrix.ps1` (confirmed at that script's lines 16 and 188, which prints `"Render the combined report with: ./scripts/Show-ColdStartMatrixReport.ps1"`), and documented as a standalone, rerunnable tool in `docs/README-readytorun_profiling.md` (lines 134, 152) and `docs/README-qualification.md` (line 103).

## Usage

| Parameter | Type | Mandatory | Default |
|---|---|---|---|
| `ArtifactsDirectory` | `string` | No | `artifacts/coldstart` (relative to the script's parent directory) |
| `ContainersDirectory` | `string` | No | `artifacts/coldstart-containers` (relative to the script's parent directory) |
| `Pattern` | `string` (`ValidateNotNullOrEmpty`) | No | `'ab-*.json'` |

```powershell
./scripts/Show-ColdStartMatrixReport.ps1

./scripts/Show-ColdStartMatrixReport.ps1 -ContainersDirectory $containerReports
```

## Dependencies

- `using module ./lib/RunLog.psm1` (line 27) — declared but its logger type is **not actually used anywhere in the script body** (no `New-RunLogger` call appears in the file); this is likely a leftover from a shared template with `New-RunProfile.ps1`/other scripts in the folder.
- `Import-Module (Join-Path $PSScriptRoot "lib/$module.psm1") -Force` for `RunEncoding` and `RunFormat` (line 35) — supplies `Read-RunTextFile` (line 94) and `Format-RunTable`/`Format-RunDuration`/`Format-RunDataSize` (lines 121, 124, 77).
- No external process is invoked; this script only reads JSON files from disk and formats console tables.
- Assumes the on-disk report schema produced by `Invoke-ColdStartGate.ps1`/`Invoke-ContainerColdStart.ps1` — specifically `Parameters.BaselineLabel`/`CandidateLabel`, `Environment.RuntimeIdentifier`, `Summary.Import`/`'First call'`/`'Second call'` (each with `.Verdict`/`.Difference.Median`), and `Footprint.DifferenceBytes`/`HostedDifferenceBytes`/`PackageDifferenceBytes`.

## Side effects

- None beyond console output (`Format-RunTable` writes to the host). No files are written, modified, or deleted; this is a pure read-and-render tool, consistent with its own `.DESCRIPTION` claim that it never reruns a measurement.

## Findings

- A row-level parse failure is deliberately isolated: the `try/catch` around each file's processing (lines 92-118) ensures that one unreadable or malformed report becomes a single `"unreadable: $_"` row (line 117) rather than aborting the whole render for every other valid report — a thoughtful resilience choice explicitly called out in the script's own `.DESCRIPTION` (lines 11-12: "a report that fails to parse or is missing an expected field is reported as a row-level error, not a hard failure of the whole render").
- DESIGN: `using module ./lib/RunLog.psm1` (line 27) appears to be dead/unused — no logger is created or used anywhere in this file, unlike `New-RunProfile.ps1`, which actually uses `New-RunLogger`. This is a minor leftover-import smell (possibly copy-pasted from a shared script skeleton) rather than a functional defect, but it is worth removing to avoid confusing a future reader into thinking structured logging is happening here.
- CONVENTION: this script satisfies the repo's "UTF-8 and Unicode box-drawing tables" requirement only indirectly, by delegating entirely to `Format-RunTable` in `RunFormat.psm1` — this file itself contains no table-rendering logic to audit, so compliance with the box-drawing/alignment/`Duration`-column conventions depends entirely on that shared module (not reviewed as part of this task's file list) rather than on anything in this script.
- Schema drift is not a row-level error, contrary to the `.DESCRIPTION`: without strict mode, a missing field reads as `$null`. A missing phase shows `-`, a missing RID shows `-`, and a phase without `Difference` renders as `Verdict (-)`. Only a file that fails to read or parse becomes an `unreadable: ...` row. Such a row has no footprint row, so the footprint table can be shorter than the summary table while the final count still includes it.
- No hardcoded machine-specific paths; `ArtifactsDirectory`/`ContainersDirectory`/`Pattern` are all parameterized with sensible, documented defaults.
- Tests: `test/scripts/unit/lib/Show-ColdStartMatrixReport.Tests.ps1` builds local and container run trees in TestDrive with a `Format-RunTable` double. It asserts newest-first rows across both locations, the signed verdict cells, the footprint rows, the unreadable-row fallback, and the search scope: flat local files only, `<run>/guest/<pattern>` only, and directories or files in place of either location ignored. It also covers the empty and default-location messages. The `ColdStartMatrixReportView` mutation target holds the command to `Break = 100`.

## Verdict

Fit for purpose and resilient to malformed individual reports. The remaining cleanups are the unused `RunLog` import and either strict field checks or a `.DESCRIPTION` that matches the lenient schema handling.

Shared helper imports reuse loaded modules and preserve caller command visibility across repeated invocations.

<!-- script-contract:begin -->
## Execution contract

Purpose: Renders every cold-start A/B report found on disk (Windows and every Linux container run) as one table, without rerunning any measurement. Repeatable: re-run any time after Invoke-ColdStartMatrix.ps1 (or any individua...

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
