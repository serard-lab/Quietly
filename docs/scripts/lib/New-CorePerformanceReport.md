# New-CorePerformanceReport.psm1

<!-- script-source:begin -->
Source file: [`lib/New-CorePerformanceReport.psm1`](../../../scripts/lib/New-CorePerformanceReport.psm1)
<!-- script-source:end -->

Implements [New-CorePerformanceReport.ps1](../New-CorePerformanceReport.md). Exports only "Invoke-QuietScriptNewCorePerformanceReport". Imported without name checking; import defines the command without running the operation.

# New-CorePerformanceReport.ps1

## Purpose and usage

Verifies one or more evidence bundles and writes standalone HTML, Markdown and JSON for import measurements, controlled Git scenarios and detailed PowerShell/CLR profiling.

```powershell
./scripts/New-CorePerformanceReport.ps1 -EvidenceRoot ./artifacts/matrix-evidence -OutputDirectory ./artifacts/performance-results -Revision $env:GITHUB_SHA -ExpectedReports 10 -Suite All
```

EvidenceRoot contains a bundle or downloaded bundle directories. Revision must match every manifest, but for the bundles that `-ReuseDirectory` admits. ExpectedReports defaults to zero (count check disabled); combined Core matrix reporting supplies eight for production or ten when Preview is explicitly selected. Suite accepts Core/All/Git/Integration and defaults to All. Core scopes require functional integration/profiling; Git labels those observations outside scope.

### Evidence of a row that reused its result

A pull request row that reuses the green result of an earlier run uploads the bundle of that run, whose manifest names the revision of that run ([Invoke-CiResultCache](../Invoke-CiResultCache.md)). `-ReuseDirectory` is the directory of the reuse receipts of the run:

- A bundle of another revision is read only when a receipt of kind `product` whose subject is exactly the suite of the report names that revision. Every other bundle of another revision stays a `Revision mismatch` gap, as without `-ReuseDirectory`.
- The files of such a bundle are checked against its manifest like any other.
- The Markdown and the HTML then state, right after the evidence status, how many bundles were not measured on this revision and at which revisions they were. The JSON adds `ReusedManifestCount` and `ReusedRevisions`. A report without a reused bundle holds neither the sentence nor the keys.
- A receipt that cannot be read stops the report with `CiResultReuseReceiptInvalid: <file>`, before any output.

## Validation and outputs

Rechecks referenced literal-path files and SHA-256, rejects duplicate environment identities and reports missing/modified evidence. A matching count alone cannot establish distinct complete environments. Failed functional runs can still produce readable partial output; absent Core profiles are shown as Missing (phase not reached), then the step fails qualification.

Outputs are `PERFORMANCES_RESULTS.html`, `.md` and `.json`, plus an updated/new checksum/provenance manifest. HTML uses installed ConvertFrom-Markdown, embedded CSS/UTF-8 and a restrictive content-security policy, without external scripts/styles/network. Download `serard-lab-quietly-performance-results-<revision>` and open the HTML locally; raw traces stay in per-environment bundles.

Reports include up to 50 source-line hotspots per environment and collector PID, trace/speedscope, size and hash provenance. Frame-name counts are not CPU percentages; overlapping wall durations are not additive CPU categories. Allocations are cumulative managed allocations, not retained memory. Instrumented passes remain separate from ordinary timing samples.

## Workloads, statistics and charts

Unless the suite is Git-only, the report has a `Workloads` section. It splits the evidence into five workloads: `ImportFirstCall`, `GitTransport`, `Framing`, `Metadata` and `Events`. [PerformanceWorkloads.psm1](PerformanceWorkloads.md) defines them, and [PerformanceStatistics.psm1](PerformanceStatistics.md) computes their statistics.

- **Coverage at a glance:** a chart of observations, environments and series per workload, for both the uninstrumented and the profiled lanes. Dashed boxes have no data.
- **Definitions:** the phase, evidence source and limits of every measure.
- **Charts by workload:** one bar chart per measure and variant, with one bar per environment. Each bar is a median with its N and, in HTML, its Q1–Q3 span, and has a caption with every value. [PerformanceCharts.psm1](PerformanceCharts.md) writes Mermaid into the Markdown and the same chart as inline SVG into the HTML.
- **Statistics by environment:** N, median, Q1–Q3, Min–Max and p95 for every row. A p95 that equals the largest observation is marked `(max)`. The matrix import column shows `(max of 7)` for the usual seven imports.

The **runtime note** below the matrix names each PowerShell/CLR group and its RIDs, for example musl on 7.7.1/.NET 11.0.1 against 7.7.0/.NET 11.0.0. It states that rows are neither an operating-system ranking nor a causal comparison. Hotspot lines carry the profiler workload that produced them. The JSON adds `Workloads` (flat statistics), `RuntimeNote` and `Statistics` (the method). A present workload value that is not a finite number is recorded as an evidence gap instead of being plotted.

## Dependencies and side effects

Loads TextLines, Common, PerformanceStatistics, PerformanceWorkloads, PerformanceCharts and CiResultReuse, and reads local JSON/files/hashes. Creates report output and writes all three formats before throwing PerformanceReportEvidenceIncomplete for gaps. It may extend a colocated evidence manifest. No native process, network, Git operation or publication occurs. WhatIf writes nothing.

## Critical review and verdict

`scripts/lib/New-CorePerformanceReport.psm1` limits manifest discovery to bundle roots, and literal-path checks preserve bracketed/hidden evidence. Use a separate output destination for combined rendering; there is no general source/output separation guard matching New-CoreEvidenceBundle. Evidence.Tests exercises ten synthetic environments, dual Process collectors, escaping, output checksums, missing/duplicate-profile failures and previews. Those are rendering/integrity tests, not hosted profiling evidence. The charts help scanning but are not a ranking: bars of different runners stand side by side, and the tables remain the reference. Mermaid `xychart-beta` data labels depend on the viewer's Mermaid version; the captions keep the numbers either way.

## Tests

- [`unit/lib/New-CorePerformanceReport.Tests.ps1`](../../../test/scripts/unit/lib/New-CorePerformanceReport.Tests.ps1) renders a synthetic three-environment bundle in-process through `New-CoreEvidenceBundle.ps1` and checks:
  - no gaps;
  - LF-only UTF-8 without BOM;
  - the workload sections, the event variants grid, N, quartiles and `(max of 7)`;
  - the runtime note, and the statement that frame-name counts are not CPU shares;
  - one SVG per Mermaid chart, no active content, and byte-stable output across two renders;
  - a Git-only scope without charts;
  - a non-finite value recorded as a gap, and a missing workload shown as a dashed box;
  - `-WhatIf`.
- The same file pins the exact output of three reviewed renders (complete, Git-only, incomplete) by SHA-256 of the Markdown and JSON, with the `Generated` line normalized. A deliberate change of the report updates these digests in the same change, after the new output has been reviewed; an unexplained digest change is a regression.
- `Report formatting helpers` and `Performance evidence reading` test the private functions directly (cells, numbers, median, p95, ranges, manifest reading, foreign/altered/missing evidence, the bundle of a row that reused its result and the receipts that do not admit one, guest preference, host-mode fallbacks, duplicates and failures, Core requirements, line-evidence gaps, the 50-hotspot limit, manifest update or creation, and the returned object).
- `test/scripts/integration/entrypoints/New-CoreEvidenceBundle.Tests.ps1` renders a bundle built by the real collector, complete and with a missing report. The unit tests render three environments; no test renders the full ten-environment matrix.
- PSMutant mutates the whole module, the wrapper and every private function, against its unit tests and requires 100 % (`test/scripts/psmutant.config.json`).
- The first `Describe` of the unit tests checks the written records directly, with `Write-WorkspaceJson` replaced by a double. A mutant that puts a script block in a record would otherwise reach `ConvertTo-Json -Depth 32`, whose expansion of a script block does not finish within the mutant deadline. The expensive synthetic render runs in the next `Describe`, which the mutation runner's bail mode skips once a test has failed.

## Structure

The exported wrapper only orchestrates. Private functions carry one responsibility each:

| Function | Responsibility |
|---|---|
| `ConvertTo-QuietReportCell`, `Format-QuietReportRow`, `Format-QuietReportNumber`, `Get-QuietReportMedian`, `Format-QuietReportP95`, `Format-QuietReportRange` | Markdown cell escaping and number formatting |
| `Get-QuietPerformanceManifestFiles`, `New-QuietPerformanceEvidence`, `Select-QuietPerformanceSummaryEntries`, `Add-QuietPerformanceManifest` | Bundle discovery and integrity checks of one evidence manifest |
| `Get-QuietPerformanceHostMode`, `New-QuietPerformanceRow` | One matrix row per environment |
| `Add-QuietPerformanceScenarioLines`, `Add-QuietPerformanceProfiling`, `Add-QuietPerformanceWorkloads`, `Add-QuietPerformanceSummary` | Reading one summary: scenarios, profiling, workloads and Core requirements |
| `Add-QuietReportChart`, `Add-QuietReportWorkloadSections`, `New-QuietPerformanceReportDocument` | Markdown/HTML report body |
| `Get-QuietPerformanceHtmlHead`, `Write-QuietPerformanceReportFiles`, `Write-QuietPerformanceReportManifest` | Writing the three outputs and the checksum manifest |

The JSON report and manifest records use ordered dictionaries, so two renders of the same evidence are byte-identical in every process. A summary without a Core suite (Git-only scope) is not filtered for Core scenarios.

## Required startup and storage timings

Core reports require the FreshProcessStartup campaign and seven first-call / 21 warm-call observations for each applicable telemetry-on phase. Missing or malformed phase evidence produces an explicit gap and PerformanceReportEvidenceIncomplete after partial output is saved. The Markdown and self-contained HTML contain separate charts and definitions for result construction, metadata projection, save round-trip, queue wait, same-path gate wait, validation/metadata JSON, writer preparation and SQLite write. Ordinary and diagnostic totals are separate controls. Telemetry-off storage values remain unavailable.

Review: missing timer series are checked independently of the success flag in the supplied summary. Tests supply deterministic complete/missing/nonfinite fixtures and verify Markdown/Mermaid, HTML/SVG, JSON and no-write WhatIf. Verdict: complete supplied timing evidence does not establish a causal performance improvement; that requires a matched before/after campaign.

## Line endings

Fixed finding: line endings were normalized by replacing CRLF only, so a lone CR survived in LF-only output. They now go through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, which also converts a lone CR and keeps every other character.

<!-- script-contract:begin -->
## Execution contract

Purpose: Produces readable per-job or combined performance evidence without requiring a CLR trace viewer.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

Read-only property projections use script blocks so metadata remains available during WhatIf; mutating operations retain their existing operation guards.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
