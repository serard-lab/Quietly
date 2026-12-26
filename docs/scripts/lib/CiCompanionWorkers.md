# CiCompanionWorkers.psm1

<!-- script-source:begin -->
Source file: [`lib/CiCompanionWorkers.psm1`](../../../scripts/lib/CiCompanionWorkers.psm1)
<!-- script-source:end -->

`WorkerBudget` is the shared budget for concurrent suite workers. The caller still limits simultaneous suites with MaxConcurrency. Internal slots are the integer quotient of the budget by the admitted suite-slot count, with a minimum of one; no extra slot is invented. For All with a budget of four and two suites, Git and Vagrant each receive two, then apply their own case policy/cap. Omitting WorkerBudget preserves one internal slot per admitted suite. Budgets one/two therefore keep inner concurrency at one. Core qualification still precedes all companion admissions, and individual case children remain single-slot. The owned optimization regression verifies both legacy one-slot isolation and the four-slot/two-suite distribution.

## Purpose

Runs selected companion test suites concurrently only after a successful complete Core result. Git and Vagrant use separate PowerShell processes inside the same already prepared runner or Linux container, sharing its immutable toolchain image and compiled checkout.

## Usage

`Invoke-TestWorker.ps1 -Suite All` invokes `Invoke-QuietCiCompanionWorkers` after accepting Core's integration evidence. At most two companions execute simultaneously, bounded further by `MaxConcurrency`. Each child receives its share of the explicit WorkerBudget (one internal slot by default) and its own report directory, measurement database and test configuration. Single-suite runs retain their existing execution path.

## Dependencies

`scripts/lib/Ci.Process.psm1` owns asynchronous native startup. Children run the exact current `PSHOME` executable with `-NoProfile`, so no user profile changes their behavior. Three private adapters isolate the platform and process effects: `Get-QuietCiCompanionRunner` (the host's `pwsh`/`pwsh.exe`), `Start-QuietCiCompanionProcess` (wraps `Start-CiProcess`) and `Wait-QuietCiCompanionPoll` (the 100 ms pause between scheduler passes, skipped once nothing is pending or running); unit tests replace them to observe every started process, its release and every pause. The default child entry point is `Invoke-TestWorker.ps1`; `WorkerPath` allows explicit owned process fixtures in the test companion.

## Side effects

Creates `companions/<Suite>` reports and starts owned processes with inherited output streams. It never rebuilds, downloads an image, redirects business output, publishes or installs anything. `-WhatIf` returns before directories or processes. Failures and per-process deadlines terminate remaining owned child trees; no child failure qualifies the parent.

## Findings

Each child is the only writer in its own directory. The parent never opens active
workers' mutable status.json files. It reads the independently published terminal
core-cases/<case>/case-result.json receipts once and caches their Passed/Failed states.
These receipts are written after each case process exits and remain immutable. When
the suite process exits, its final summary replaces its partial contribution to the
aggregate; the two are never added together. Ordered cases without intermediate
receipts contribute when their suite completes. Heartbeats continue between completions.

The supervisor reads terminal summary.json only after observing the worker exit.
Its existing exit-code/state/suite-count gates remain mandatory. Malformed, duplicate
or invalid case receipts remain explicit errors; completed-case progress is not a
qualification waiver. The parent writes only its own aggregate, never a child report.

`test/scripts/unit/lib/CiCompanionWorkers.Tests.ps1` checks the progress reader: nothing counted before the
first receipt, each receipt counted once, a counted receipt never reopened, even rewritten or held exclusively by
another process, Unicode case names, and invalid, duplicate and malformed receipts. Aggregation reads only the
immutable case receipts, never a mutable status file, so it needs no new report protocol or change to the shared JSON
writer and visible monitor.

`CoreSummary` is mandatory, so binding refuses null; a summary without `Failed`, with failures, partial or incomplete is rejected before creating child directories. A worker that already exited is released in `finally` too: `Kill` does nothing for an exited process. The Core prerequisite is checked before creating child directories. Each actual child exit code and saved terminal summary must succeed. Reports are returned in declaration order. Real-process regressions require both sibling start markers, distinct PIDs, preserved RID/TTY arguments, rejection of failed/partial Core, failed child rejection and no-effect preview.

Parallelism is within one matrix target, not separate GitHub jobs or agents. This preserves one build and one image download per target. A shared runner remains unsuitable for controlled concurrent performance comparisons; Core's samples finish before companion fan-out.

## Unit tests and mutation

[CiCompanionWorkers.Tests.ps1](../../../test/scripts/unit/lib/CiCompanionWorkers.Tests.ps1) drives the scheduler with a stand-in worker script in its own runspace under a 40-second watchdog, so a mutant that never returns fails instead of hanging. It checks the exact argument vector (`-NoProfile` first), the working directory, declaration-order results, the shared worker budget and measured peak concurrency over seven budget combinations, progress from receipts and summaries (each receipt once, callback output discarded), the existing-directory refusal, every worker failure gate, the deadline and the stop of sibling workers, and that every started process is released. `Read-QuietCiCompanionProgress` is tested directly over valid, rewritten, invalid and duplicate receipts. Further tests cover the default worker path, the `-WhatIf` message and the stop of a worker's own child processes at the deadline. The module is a mutation target (`CiCompanionWorkers`, Break 100); its single declared equivalent is the deadline comparison `-gt`/`-ge`, since two clock readings never meet at the exact tick.

## Verdict

Suitable for shared-image companion validation. Hosted Linux and ARM64 qualification remains the responsibility of the complete CI matrix.

<!-- script-contract:begin -->
## Execution contract

Purpose: Starts one companion worker process with inherited streams (adapter replaced by test doubles).

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
