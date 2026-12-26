# TestCaseScheduling.psm1

<!-- script-source:begin -->
Source file: [`lib/TestCaseScheduling.psm1`](../../../scripts/lib/TestCaseScheduling.psm1)
<!-- script-source:end -->

Case workers accept the owning declared SuiteName, defaulting to Core for existing callers. Git and Vagrant consume their own policies and write their own plans. Git currently has no isolated case opt-in because of shared fixtures/history; Vagrant explicitly opts in six pure parser cases. Both manifest caps are two. Ordered/Exclusive barriers apply within the owning suite. The All suite coordinator separately divides its shared budget among concurrent companion suites; an isolated individual case always receives one internal worker.

## Purpose and usage

Resolve a test companion's inert `PrivateData.Quietly.TestExecution` declaration, prepare an ordered execution plan and run explicitly eligible batches in isolated PowerShell processes.

```powershell
Import-Module ./scripts/lib/TestCaseScheduling.psm1
$names = @('first', 'second')
$policy = Get-QuietTestExecutionPolicy -ManifestPath ./Companion.Tests.psd1 -CaseNames $names
$plan = Get-QuietTestExecutionPlan -CaseNames $names -Policy $policy -MaxConcurrency 4
```

`Get-QuietTestExecutionPolicy` defaults an absent declaration to Ordered with one worker. Malformed declarations, orphan case names, unknown modes/fields, invalid caps/timeouts and missing reasons fail. `Get-QuietTestExecutionPlan` preserves declaration order and groups only adjacent IsolatedProcess cases. Ordered and Exclusive cases remain individual barriers. The effective cap is the smaller of the caller budget and manifest MaxParallelCases.

## Effects and dependencies

Import is silent and function-only. Planning reads a PowerShell data file without importing its module or executing tests. `Invoke-QuietTestCaseWorkers` supports standard WhatIf/Confirm; the guard precedes directory creation, helper loading and process starts. It uses `scripts/lib/Ci.Process.psm1` and the exact current PSHOME executable, started with `-NoProfile`, with inherited native streams and no automatic output capture or spool. Three private adapters isolate the platform and process effects: `Get-QuietTestCaseRunner` (`pwsh`/`pwsh.exe`), `Start-QuietTestCaseProcess` (wraps `Start-CiProcess`) and `Wait-QuietTestCasePoll` (the 50 ms pause between scheduler passes, taken only while something runs or may still start).

Every child gets an owned report directory, owning companion’s exact case filter, CaseWorker flag and MaxConcurrency one. The shared worker initializes its private configuration/SQLite and prevents recursive fan-out. RID, host/runtime expectations and TTY scope are preserved. A parent validates terminal case name, selection, PID/RID, counters, suite/state/exit consistency and bounded report size. A deliberately partial single-case child is accepted only as one case inside its parent; it never becomes an independent full qualification.

Failure closes admission when requested and drains already running cases. Timeouts kill owned process trees and become failed case receipts. Cancellation and exceptional exits clean up every still-owned process in finally. Results retain declaration order; parent callbacks aggregate counters once. Existing child directories are rejected rather than reused. Native fixture processes inside a case are not separate scheduled test slots; parallel-eligible cases must not launch their own competing test-worker pool.

## Critical review

- `scripts/lib/TestCaseScheduling.psm1`: declarative permission is explicit, default execution remains ordered, and barriers prevent overlap with measurement or source-lock cases. Declarations require code review; a field is not proof of isolation.
- The Git companion case `parser mutation catalogues build in isolation, two at a time, after every other case` plans the Git catalogue and runs one parser mutation catalogue against a process double.
- [test/scripts/unit/lib/TestCaseScheduling.Tests.ps1](../../../test/scripts/unit/lib/TestCaseScheduling.Tests.ps1) runs the scheduler in its own runspace under a 60-second watchdog, so a mutant that never returns fails instead of hanging, with adapter doubles that record each started process and pause. It covers each policy validation alone and its accepted boundaries (including a manifest whose data syntax is valid but whose bytes are not strict UTF-8), the plan's grouping and budget, the exact child argument vector and directory name, every terminal-summary gate, each alone with every other field agreeing (suite and case counts, name, partial/incomplete, states, counters, exit code, PID, RID, the exact 4 MiB limit), the receipt bytes (UTF-8 without a byte order mark, one final LF), round-trip UTC times, the default shared worker path, the WhatIf message, runs with and without callback, draining after the first failure, timeouts that stop the whole worker tree, cancellation during a run (the workers' own child processes included) and the release of every process. A non-hashtable policy or a missing field fails the field checks with `TestExecutionPolicyInvalid`, so no separate type-and-count check precedes them. The module is the `TestCaseScheduling` mutation target (Break 100); its only declared equivalent is the deadline comparison `-le`/`-lt`, since two clock readings never meet at the exact tick.
- Core, Git and Vagrant consume their own manifest/catalogue policies. Suite-level Git/Vagrant fan-out still follows accepted Core; the case-worker protocol carries the owning declared suite.
- Reports establish observed worker behavior, not hosted speedup or control over unrelated workstation/runner processes. Internal native fixtures can still use CPU; measure hosted duration/memory before widening the eligible set or concurrency cap.

## Verdict

Bounded process isolation for reviewed cases with conservative barriers and engine-independent orchestration. No new build, runner, container image or image download is introduced.

<!-- script-contract:begin -->
## Execution contract

Purpose: Starts one case worker process with inherited streams (adapter replaced by test doubles).

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

Read-only property projections use script blocks so metadata remains available during WhatIf; mutating operations retain their existing operation guards.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
