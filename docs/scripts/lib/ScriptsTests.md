# ScriptsTests.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsTests.psm1`](../../../scripts/lib/ScriptsTests.psm1)
<!-- script-source:end -->

## Purpose and usage

Pure functions behind [Invoke-ScriptsTests.ps1](../Invoke-ScriptsTests.md). Import is inert. Nothing here starts a process, imports Pester or writes a file.

`Assert-QuietScriptsTestPathCharacters` checks control characters before the characters forbidden by the host path API. Path containment ignores case only on Windows. The coverage reader parses exclusions once per file across executed and missed commands. It compares the unrounded percentage to the target, then reports two decimal places. Status transitions require the exact spelling of the initial and final states.

| Export | Contract |
| --- | --- |
| `Get-QuietScriptsTestPlan` | Discovers `*.Tests.ps1` under `unit/` and/or `integration/` for `-Kind`, skipping links, and sorts them in ordinal order. `-Path` narrows the selection through `Resolve-QuietScriptsTestPath`. Returns `{Kind, TestsRoot, Files, FullNameFilter, Tag, ExcludeTag, Partial}`. `Partial` is true exactly when a selector or a non-blank filter is present. A tests root the platform cannot resolve throws `ScriptsTestPathInvalid: tests-root-unresolvable`; a missing or linked one throws `ScriptsTestPathInvalid: tests-root`. An empty selection throws `ScriptsTestSelectionEmpty`. |
| `Resolve-QuietScriptsTestPath` | Validates one selector. Failures throw `ScriptsTestPathInvalid: <reason>`, where the reason is one of `empty`, `control-character`, `invalid-character`, `parent-segment`, `outside-root`, `missing`, `link` or `not-a-test-file`. The value itself is never echoed. |
| `Get-QuietScriptsCoverageTargets` | Reads `coverage.targets.psd1` (`Threshold` 0–100, `Paths` relative to the scripts root) and resolves the paths against the scripts root under test. Errors: `ScriptsTestCoverageTargetsMissing` and `ScriptsTestCoverageTargetsInvalid: <reason>`. |
| `New-QuietScriptsPesterConfiguration` | Returns a JSON-serializable hashtable for `New-PesterConfiguration -Hashtable`: run paths, non-blank filters, Detailed plaintext output, JUnit output and, optionally, JaCoCo coverage with `CoveragePercentTarget`. |
| `Get-QuietScriptsCoverageExclusions` | Lists the lines of one library that its source marks Windows-only (see below), as a sorted `int[]`. A misplaced marker throws `ScriptsTestCoverageMarkerInvalid: <file>:<line>`. |
| `ConvertTo-QuietScriptsCoverageCommands` | Lists the commands Pester analyzed in one process, as `Executed` and `Missed`, each named `library:start line:start column:end line:end column` with the library relative to the scripts root. A coverage group saves them so that the run can merge several processes. A result without coverage data lists none. Outside Windows, a command that starts on a line marked Windows-only is left out of both lists. |
| `ConvertTo-QuietScriptsTestReport` | Maps a Pester result, or any malformed object, to `{Project='Scripts.Tests', Kind, State, Passed, Failed, Skipped, NotRun, Total, Partial, Incomplete, Seed, Files, Coverage, Cases}` without throwing. Given `-CoverageCommands`, it computes the coverage percentage from those lists instead of Pester's. See the rules below. |
| `ConvertTo-QuietScriptsXmlText` | Returns text that XML 1.0 can hold. ANSI escape sequences are removed and every other forbidden character is written as `U+XXXX`. A null text yields the empty string and a lone surrogate becomes U+FFFD. |
| `Protect-QuietScriptsTestResult` | Makes XML-safe, in place, every text of a Pester result that the JUnit report holds: each test's `ExpandedPath`, plus `DisplayErrorMessage` and `DisplayStackTrace` of the tests' and containers' error records. Returns the number of texts changed. The worker calls it before `Export-JUnitReport`, because Pester's own export fails the whole run on a control character (for example the ANSI colors of an error captured from a child process). |
| `New-QuietScriptsTestStatus` | Returns the `Running` status fields that [Watch-Tests](Watch-Tests.md) and `Wait-WorkspaceWorker` read, with `Expected` null and `ExpectedPartial` false until a parallel run counts its tests, and the monitor's `Counters` columns `Passed`, `Failed`, `Skipped`, `Inconclusive` (all 0) and `Items` (`-`), which replace `Passed` and `Failed` in the monitor. |
| `Update-QuietScriptsTestStatus` | Moves `Running` to exactly one terminal state, from a report or from a crash message (`Crash` with `Failed + 1`). A status with `Counters` gets a copy whose `Passed`, `Failed` and, from a report, `Skipped` follow the terminal counts. Any other transition throws `ScriptsTestStatusTransitionInvalid`. |
| `Get-QuietScriptsTestExitCode` | Returns 0 for `Success` only and 1 for every other state. |
| `Test-QuietScriptsTestsApplicable` | Returns `True` when `<WorkspaceRoot>/test/scripts` is a directory and `False` when it is not and `src/` is absent (a flat commit fixture). With `src/` and no test tree it throws `ScriptsTestsRootMissing: test/scripts`. The ScriptAnalyzer and ScriptsInventory checks call it first. |

Path validation rejects control characters before testing platform-specific invalid characters. On Linux, .NET identifies NUL as the sole invalid path character and the earlier check already rejects it. The mutation catalogue records those equivalents for Linux. Windows tests cover the additional invalid characters, including at the start of a path. [.NET Unix implementation](https://github.com/dotnet/runtime/blob/v10.0.0/src/libraries/System.Private.CoreLib/src/System/IO/Path.Unix.cs#L11-L13)

### Windows-only lines

Some library code can only run on Windows: Defender exclusions, process metadata read through CIM, alternate data streams, retries of a file that another process holds, and the Windows branch of a platform selection. A Linux run cannot reach it, so a comment in the source marks it:

- `# coverage: windows-only` at the end of a line marks that line;
- `# coverage: windows-only begin` and `# coverage: windows-only end`, each on its own line, mark every line from one to the other.

Outside Windows, the commands that start on a marked line count neither as executed nor as missed. On Windows the markers change nothing: the Windows run still measures every marked line, so the 100 % threshold still covers the Windows code. The script mutation campaign does not read these markers. It runs PSMutant with `coveredLinesOnly`, so a mutant on a line that its module's tests never run counts as not covered, and the 100 % gate ignores it (see [Invoke-ScriptsMutation.ps1](../Invoke-ScriptsMutation.md#configuration)). Outside Windows the tests never run a marked line, so only a campaign run on Windows judges its mutants. In CI, every module is mutated on Ubuntu, and those that `_windows` of `psmutant.config.json` lists on Windows as well. The marked lines of any other module get no mutation verdict in CI, only the coverage threshold of the Windows run. A marker never hides code that a Linux test could reach: such code gets a test that runs on Linux.

Rules applied by `ConvertTo-QuietScriptsTestReport`:
- `Failed` counts failed tests, failed blocks and failed containers.
- `Passed + Failed + Skipped = Total` always holds.
- A null or malformed result, zero executed tests, or missing requested coverage marks the report `Incomplete`. A property whose getter throws reads as absent: PowerShell returns null for it instead of raising.
- `Success` requires a complete report, no failure, and, when coverage was requested, the threshold met.
- `Failures` holds one entry per error record of a failed test, then of a failed block (a `BeforeAll` or `AfterAll` that threw), then of a container. A failed test or block without any record still gets one entry: a `BeforeAll` that throws fails the tests of its block without giving them a record, and only the block holds the error. A record without a message is listed by its text.

## Dependencies and side effects

Only .NET path, enumeration and parsing APIs, plus `Import-PowerShellDataFile` for the targets file. Path comparison is case-insensitive on Windows only.

## Critical review and verdict

Tests: `test/scripts/unit/lib/ScriptsTests.Tests.ps1`. It covers:
- plans per kind;
- typed rejections;
- links, where the host can create them;
- 400 fuzzed selector sets, where only typed errors may occur and no file escapes the root;
- a property that `Partial` is true exactly when the run is narrowed;
- a property that Pester 6 accepts every generated configuration;
- 500 fuzzed results that keep the invariant, and a result whose getter throws;
- status transitions;
- the exhaustive applicability product (test tree as directory, file or absent, crossed with `src/`).

The library is a PSMutant module of `test/scripts/psmutant.config.json`, mutated by [Invoke-ScriptsMutation.ps1](../Invoke-ScriptsMutation.md). The platform comparison of `Test-QuietScriptsPathWithin` is a single ternary, so coverage sees the same command on Windows and Linux.

<!-- script-contract:begin -->
## Execution contract

Purpose: Discovers the *.Tests.ps1 files selected by kind, paths and filters, in ordinal order.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
