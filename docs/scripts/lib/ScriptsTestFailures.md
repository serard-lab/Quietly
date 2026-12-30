# ScriptsTestFailures.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsTestFailures.psm1`](../../../scripts/lib/ScriptsTestFailures.psm1)
<!-- script-source:end -->

## Purpose and usage

Lists the failures of a script test run, for [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md). Import defines the commands without running anything.

- `Write-QuietScriptsTestFailures -Report -RunDirectory` is what a worker of [ScriptsTestWorkers.psm1](ScriptsTestWorkers.md) calls once its report is built. When the report counts a failure, it prints `Failed test details (<n> failure(s)):`, then `[FAILED] <name>` and, indented, `File: <file>` and `Message: <message>` for each failure, and writes the same lines, each followed by the stack trace, to `failures.log` in the run directory (UTF-8, LF). The console shows `Failure details: <path>` instead of the traces: the worker log is the primary CI log, and a stack trace would flood it. A report that counts failures without one record prints `No per-test error records were available. Full report: <run>/report.json` and writes no file.
- `Write-QuietScriptsTestFailureSummary -Report -FailuresLog [-Limit]` is what the launcher of [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md) calls once its worker has ended, on the `report.json` it reads back. It prints `Failures (<n>):`, then for at most `Limit` failures (1 to 1000, 20 by default) `[FAILED] <name> (<file name>)` and the first line of the message, cut at 200 characters, then `… and <k> more` and `Failure details: <FailuresLog>`. It prints nothing for a missing report or one without failures. The worker prints every failure, but the supervisor forwards at most four lines of worker output per poll and six at the end, so a long list printed in one burst reached the console cut to its last entry.

## Dependencies and side effects

Imports nothing. `Write-QuietScriptsTestFailures` creates the run directory when it is missing and writes `failures.log` there; both functions write to the host.

## Critical review and verdict

The two lists are written by two processes on purpose: the worker's is complete and goes to its log, the launcher's is bounded and survives the supervisor's forwarding. Both read the report, never Pester's objects, so a report read back from JSON prints the same. `Write-QuietScriptsTestFailureSummary` reads each field by name through a helper, because strict mode refuses a member that the worker did not write.

[`unit/lib/ScriptsTestFailures.Tests.ps1`](../../../test/scripts/unit/lib/ScriptsTestFailures.Tests.ps1) covers both functions: a run without failures, a report without failure records, the printed lines and the stack traces kept in `failures.log`, a failure whose details are blank, a report given as a dictionary or as an object, the limit with its bounds and its default, and the cut of a long message. No test starts a process. The library is the `ScriptsTestFailures` mutation target (Break 100).

<!-- script-contract:begin -->
## Execution contract

Purpose: Prints the name, file and message of each failure of a saved report, and saves them with their stack traces in failures.log.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
