# CampaignReports.psm1

<!-- script-source:begin -->
Source file: [`lib/CampaignReports.psm1`](../../../scripts/lib/CampaignReports.psm1)
<!-- script-source:end -->

`Write-QuietCampaignReport` writes measurement tables in Markdown and offline HTML and appends them to the optional job summary. Download the artifact to open `report.html` in a browser or view `report.md` directly.

- `ScriptMutation` reads the `result.json` of one PSMutant batch: a chart of killed, timed-out and surviving mutants per module, then the score table and the survivors in Markdown ([ScriptMutationReport](ScriptMutationReport.md)). PSMutant's own `report.json` is not read.
- `Component` reads the JSON catalogues under `mutation-evidence/`. It reads PowerShell profiling traces under `profiling/` and shows up to eight functions and lines by self time in milliseconds. A companion performance run provides `component-performance.json`, whose measured test-run duration is rendered in the report.

The report prints the original step outcome even if evidence is missing or partial. The renderer reads only the campaign's owned evidence and keeps the machine-readable files intact.

Both reports use UTF-8 without a byte order mark and LF line endings. Tables keep finite, nonnegative measurements, including zero, with up to three decimal places. Titles have a 120-character limit. Headings and Markdown row labels have a 100-character limit. The HTML table escapes the full row label.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads one JSON file from the selected campaign directory when present.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
