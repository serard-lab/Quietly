# Watch-Tests.psm1

<!-- script-source:begin -->
Source file: [`lib/Watch-Tests.psm1`](../../../scripts/lib/Watch-Tests.psm1)
<!-- script-source:end -->

Implements [Watch-Tests.ps1](../Watch-Tests.md). Exports only "Invoke-QuietScriptWatchTests". Imported without name checking; import defines the command without running the operation.

# Watch-Tests.ps1

## Purpose

This is the shared, read-only visible-monitor UI for every test run, mutation campaign, container CI
job, GitHub run watch, gallery publish, and workstation smoke test in the repository. It solves the
problem AGENTS.md mandates directly: "every test run started by an agent also gets a visible
PowerShell Core (pwsh) monitoring window ... started in the background and opened at the same time."
Rather than every orchestration script re-implementing a resizable, bordered status table, they all
launch this one script in a new `pwsh -WindowStyle Normal` window pointed at their own `RunDirectory`.
It is launched by: `Common.psm1`'s `Wait-WorkspaceWorker` (restart path),
`ContainerScriptsTests.psm1`, `ScriptsTests.psm1`, `ScriptsWorker.psm1`, `ScriptReview.psm1`,
`Invoke-ContainerRuntimeDiagnosis.psm1`, `Invoke-ContainerColdStart.ps1`, `Invoke-ContainerCi.ps1`,
`Invoke-ContainerWorker.ps1`, `Invoke-LocalWorkflow.ps1`, `Invoke-PublishedGallery.ps1`,
`Invoke-WorkspaceCi.ps1`, `Watch-GitHubRun.ps1`, `Quietly.Tests\audit\Invoke-Audit.ps1`,
`Invoke-DevelopmentWorkstationSmoke.ps1`, `Invoke-AlpineImageSmoke.ps1`, `Invoke-GitHubCiSmoke.ps1`,
`Invoke-PersistentShellBenchmark.ps1`, `Invoke-UiConsoleSmoke.ps1`, `native-tests\Invoke-PtyMutation.ps1`,
`native-tests\Invoke-PtyTests.ps1`, `tools\Invoke-TelemetryQualification.ps1` and the Vagrant
`Invoke-ProviderSmoke.ps1` (all confirmed by grep) — i.e. essentially every test/CI launcher in the
repository. It is also documented as a
stand-alone "reopen a finished report" tool: `docs/README-container-runtime-diagnosis.md:174` and
`docs/audits/2026-11-08-emit-listeners-and-vagrant.md:114` both show
`./scripts/Watch-Tests.ps1 -RunDirectory <path>` used to reopen a past run's saved result.

## Usage

```
[CmdletBinding()]param([Parameter(Mandatory)][string]$RunDirectory)
```

- `RunDirectory` (string, mandatory) — directory containing `status.json` (live/progress state) and,
  once terminal, `summary.json` (final saved result). No other parameters; everything else (interval,
  column widths, theme) is computed internally.

Example:

```powershell
pwsh -NoProfile -File ./scripts/Watch-Tests.ps1 -RunDirectory C:\...\artifacts\tests\host-stable-fixed
```

## Dependencies

- Imports `Monitor.Time.psm1` for `Get-QuietMonitorDuration` (the `Duration` column formatter:
  `1s`/`1m30s`/`1h`-style compact units) and `ReportStreaming.psm1` for the live log tails.
- No external process, no network — purely reads JSON state files and worker logs and writes to the
  console. This is consistent with AGENTS.md's stated exception: "The monitor is read-only and only
  reads the run's own output and progress files. This is the one exception to running CLI commands
  through `quiet`."
- Filesystem assumption: `RunDirectory/status.json`, written by *some other, already-running* worker
  process (not this script) using the same atomic-rename pattern as `Write-WorkspaceJson` — this
  script's `Read-RunState` explicitly opens the file with
  `FileShare.ReadWrite | FileShare.Delete` to tolerate the writer atomically replacing it mid-read on
  Windows.

## Side effects

- None on disk: this script only reads `status.json`/`summary.json`; it never writes any file.
- Every `[Console]` call goes through five module helpers: `Test-QuietWatchInteractive`, `Set-QuietWatchTitle`, `Set-QuietWatchCursorVisible`, `Get-QuietWatchConsoleSize` and `Write-QuietWatchFrame`. `Wait-QuietWatchInterval` waits between two frames. Tests replace them to drive the interactive loop without a console or a delay. Every helper but `Test-QuietWatchInteractive` and `Wait-QuietWatchInterval` also takes a `-Console` type, `[Console]` by default, so a test can check it against a fake console.
- Mutates console state: sets the window title (`Set-QuietWatchTitle`), disables the cursor
  (`Set-QuietWatchCursorVisible $false`, restored in the loop's `finally` block), and repeatedly
  repositions the cursor to `(0,0)` and rewrites lines in place (`Write-QuietWatchFrame`) — this is a
  genuine in-place refresh, not a `Clear-Host`, so the window does not blink.
- Terminates itself (`break` out of the poll loop, then exits the script, closing the window since nothing keeps
  the host alive and there is no `-NoExit` anywhere in this file or its launchers) once `state.State`
  is one of `Success`/`Failed`/`Crash`/`Timeout`/`Cancelled` **and** `summary.json` exists — this
  double condition (terminal state *and* summary file present) correctly avoids closing the window on
  a transient terminal-looking status that hasn't been durably saved yet.

## Findings

- No bugs found in the headline AGENTS.md compliance checklist — and this script is, in fact, the
  single most AGENTS.md-compliant script in this review batch for its specific rule set:
  - First line identifies project and task: `"Project: <Project> | Task: <Task>"`, also set as the
    window title, with a narrower fallback (`P:... | T:Tests`) under 75 columns.
  - Workspace path and project directory are shown as the next two lines.
  - The table uses literal `|` separators between every column (`'|'+($cells -join '|')+'|'`) and
    Unicode box-drawing top and bottom borders (`┌┬┐`, `└┴┘`, `─`) — genuinely bordered, not
    `Format-Table`.
  - A `Duration` column exists with compact units (`Get-QuietMonitorDuration` produces `1s`/`1m30s`/
    `1h5m`).
  - A `Total` column shows the status's `Expected` count, followed by `+` while `ExpectedPartial` is true, and `-` when the status has none; the narrow layout prints it after `Passed` and `Failed`. A parallel script test run fills it (see [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md)).
  - A status that carries `Counters` (a mutation campaign: `Killed`, `Survived`, `Timeout`, `Cached`) shows one column per counter, 9 wide, in place of `Passed` and `Failed`; the narrow layout lists them the same way.
  - On an interactive console, the test marks of the log tail are colored (`Format-QuietReportMarks`) after the clipping, so their escape sequences never count as width.
  - Column widths are recomputed every poll iteration from `[Console]::WindowWidth`/`WindowHeight`
    (`Get-QuietWatchConsoleSize`), not just once at startup — satisfying the "recalculate even if data hasn't changed"
    dynamic-resize requirement.
  - Visible-width measurement (`Get-DisplayWidth`) explicitly strips ANSI escape sequences
    via regex before measuring, and accounts for East-Asian-wide Unicode ranges and combining marks —
    matching the "do not count ANSI sequences as visible characters" / "measure actual Unicode display
    width" requirements precisely.
  - Cell truncation (`Format-Cell`) truncates on text-element (grapheme) boundaries and
    appends `…` rather than splitting a Unicode character or silently wrapping — matching "truncate
    explicitly with `…`" and "without causing automatic line wrap."
  - The cursor is disabled while interactive and explicitly restored in the poll loop's `finally`
    block — matching "make cursor disabled when using/coding watchers."
  - Auto-closes on any terminal state once the summary is durably saved, with no `-NoExit` and no
    prompt for keyboard input — matching "Automatically close ... Do not ask the user ... or wait for
    keyboard input."
  - Redirected/non-interactive output produces one static, readable table at a fixed fallback width
    (110×20) with no cursor-repositioning loop — matching the "static table, explicit
    fallback width, no cursor-reposition sequences" rule for redirected output.
- DESIGN: for a multi-run report (`$state.Runs`, used for combined Windows+Linux runs), the counter
  and `Total` columns are hardcoded to `'-'` for every row (`@($names|ForEach-Object {'-'})+@('-')`)
  regardless of whether the per-run object actually carries its own pass/fail counters. If `$run` does
  carry such counters (as the single-run branch does via `$state.Passed`/`$state.Failed`), this unconditionally
  discards them instead of falling back to `'-'` only when truly unknown — worth checking against the
  actual `$run` schema producers (outside this file) to confirm whether real data is being thrown away
  here, since AGENTS.md explicitly asks for "available test counters" to be shown, not suppressed.
- DESIGN: there is no self-imposed maximum run time or heartbeat-staleness check inside this script
  itself — if the writer process dies without ever reaching a terminal state (and without the external
  supervisor in `Wait-WorkspaceWorker` noticing, e.g. when this script is reopened standalone per the
  documented "reopen a report" use case against a directory whose writer has already vanished), the
  `do {...} while($true)` loop polls forever with no self-termination or staleness
  warning. In the supervised case this is fine (an external `Wait-WorkspaceWorker` manages the overall
  timeout per AGENTS.md's monitor-restart rules), but when a user runs this script by hand against a
  stale `RunDirectory` with no live writer, it will spin at a 400ms poll interval indefinitely with no
  "no update received in N seconds" indication to the viewer.
- CONVENTION: all UI text is English: the identity line (`Project: ... | Task: ...`), the report line
  (`Report: <RunDirectory>`) and the column headers (`Platform`, `State`, `Duration`, `Process`/`Job`,
  `Passed`, `Failed`, `Total`).
- Tests: `test/scripts/unit/lib/Watch-Tests.Tests.ps1` runs the monitor in one child `pwsh` with
  redirected output, which takes the non-interactive path: one 110x20 frame per call, then return. It
  asserts the exact frame of a single run (identity, the bordered table with right-aligned counters,
  `-` for a missing counter, the `Total` column with the expected count and a `+` while it is partial, error line with ANSI sequences excluded from the width, report activity
  bytes/lines), the tail of both worker logs including the pending partial line, a multi-run job
  table, a container identity, and clipping of overlong, wide-CJK, combining-mark and multi-line
  cells. Missing and malformed `status.json` render nothing. The other tests run in process with
  doubles of the console helpers: exact frames of both layouts, the title, the cursor, the 400 ms
  interval and the close after `summary.json`. The library is a PSMutant target. No test drives a real
  interactive console or resizes it between two frames, and the nested width/clipping helpers still
  have no property or fuzz campaign.
- No security concern: this script only reads JSON it or a co-operating sibling script wrote into a
  caller-supplied directory; `RunDirectory` is not validated against path traversal, but since this is
  a local, developer/CI-supplied path (not external/untrusted input), that is low risk here.

## Verdict

This is the best AGENTS.md-compliance match in the whole batch for the monitoring-window and table
rules, and no correctness bug was found in its core rendering/closing logic. The two things worth
prioritizing are: (1) confirming whether the multi-run `Passed`/`Failed` columns are discarding real
per-run counters by hardcoding `'-'`, and (2) adding fuzz coverage for `Format-Cell`/
`Get-DisplayWidth`, which the frame tests exercise only through fixed examples.

## Live report tail

The read-only monitor incrementally reads the run's existing worker stdout/stderr through ReportStreaming.ps1. It preserves fragmented UTF-8 and displays bounded tails plus byte/line activity separately from test counters. The viewport adapts to terminal dimensions, keeps project identity visible and hides the cursor while active. Complete evidence stays in the existing logs; the monitor closes after the saved terminal report.

<!-- script-contract:begin -->
## Execution contract

Purpose: Read-only resizing monitor; closes automatically after a saved terminal result.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

Read-only property projections use script blocks so metadata remains available during WhatIf; mutating operations retain their existing operation guards.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
