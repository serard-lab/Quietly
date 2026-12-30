# Incremental run report streaming

<!-- script-source:begin -->
Source file: [`lib/ReportStreaming.psm1`](../../../scripts/lib/ReportStreaming.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/ReportStreaming.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/ReportStreaming.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'New-QuietReportStream','Read-QuietReportStream','Format-QuietReportMarks','Format-QuietTestCaseFailure'
```


## Usage

imported; create `New-QuietReportStream -Path <run-owned-log>`; poll `Read-QuietReportStream -State $state`.

## Dependencies and effects

Reads at most 64 KiB per poll with incremental strict UTF-8 decoding; keeps a bounded line tail and partial record. Does not write or start a process. Watch-Tests and Wait-WorkspaceWorker share this implementation. `Format-QuietReportMarks -Line` colors the test marks of a line for a terminal: `✓` green, `✗` red, `∞` gray, each followed by a reset. Both callers apply it only on a terminal, so logs, redirected output and CI artifacts keep plain lines. `Format-QuietTestCaseFailure -Name -Message` describes one failed case as `✗ <name>: <message>`, on one line, with at most 1,000 characters of message; [Invoke-TestWorker.ps1](../Invoke-TestWorker.md) prints it.

## Critical review and verdict

Source: [ReportStreaming.psm1:22](../../../scripts/lib/ReportStreaming.psm1#L23). The bounded tail can omit earlier lines between polls; complete evidence stays in the run's existing log. Activity bytes/lines are not test counts. This helper never enables product event collection or raw business-output capture.

Verdict: suitable within the documented boundary; qualification evidence belongs in the companion test reports.

<!-- script-contract:begin -->
## Execution contract

Purpose: Creates caller-owned incremental UTF-8 tail state.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
