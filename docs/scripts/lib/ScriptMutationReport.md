# ScriptMutationReport.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptMutationReport.psm1`](../../../scripts/lib/ScriptMutationReport.psm1)
<!-- script-source:end -->

## Purpose

Judges a PSMutant `report.json` against the 100 % gate, or the `mutants.jsonl` journal of a run stopped without one. It renders the outcome as Markdown, and checks that the `result.json` files of the CI batches together cover every selected module, each passing. It also reads those files, and lists the survivors that the gate counts. Used by [Invoke-ScriptsMutation.psm1](Invoke-ScriptsMutation.md), [Assert-ScriptMutationShards.ps1](../Assert-ScriptMutationShards.md), [Get-ScriptMutationSurvivors.ps1](../Get-ScriptMutationSurvivors.md) and [CampaignReports.psm1](CampaignReports.md).

## Usage

```powershell
Import-Module ./scripts/lib/ScriptMutationReport.psm1 -DisableNameChecking
$outcome = Get-QuietScriptsMutationOutcome -Report (Get-Content <run>/report.json -Raw | ConvertFrom-Json) -Modules $modules -WorkspaceRoot .
ConvertTo-QuietScriptsMutationMarkdown -Outcome $outcome -State Success
Assert-QuietScriptMutationShards -Modules $config.Modules -Results $results
Get-QuietScriptMutationSurvivors -Modules $config.Modules -Results @(Read-QuietScriptMutationResults -ReportRoot <downloads>) -WorkspaceRoot .
```

| Function | Behavior |
| --- | --- |
| `Format-QuietScriptsMutationScore` | `87.5 %` in the invariant culture; `no mutant` for a null score; `partial` with `-Partial`, whatever the score. |
| `Get-QuietScriptsMutationOutcome` | `{Passed, Reasons, Score, Total, Killed, Survived, TimedOut, Uncovered, Equivalent, Reused, Files, Survivors, Expected}`. `Files` has one row per selected module, in selection order. `Survivors` lists the file, line, function, operator and description of every survivor the gate counts. PSMutant gives a declared equivalent the status `Survived` in its list of mutants too: it is left out of `Survivors` with `Get-QuietScriptMutationSurvivors`, and counted in `Equivalent`. `Expected` is null. |
| `Get-QuietScriptsMutationJournalOutcome` | The same shape, from the lines of `mutants.jsonl` when PSMutant wrote no report: a partial outcome that never passes. See below. |
| `ConvertTo-QuietScriptsMutationMarkdown` | The `report.md` of a run, from an outcome or a `result.json`: the verdict and the counts, one bullet per reason, a table of the modules, then the survivors. A missing count reads 0, and `|` and line breaks in a cell are escaped. |
| `Assert-QuietScriptMutationShards` | The completion receipt `{SchemaVersion = 1, Passed = true, Targets}` of the CI batches, or one exception that lists every issue. |
| `Read-QuietScriptMutationResults` | Every `result.json` below a directory, parsed, in path order; the other files are ignored and a missing directory holds none. A file over 4 MiB, a link, or a file that is not strict UTF-8 JSON throws `ScriptMutationShardReportInvalid`. |
| `Get-QuietScriptMutationSurvivors` | `{File, Line, Function, Operator, Description}` for each survivor of the results that `Test-QuietScriptsMutationEquivalent` does not declare, sorted by file, then line. A survivor of a file outside the configuration is kept. The inline declarations are read from `WorkspaceRoot`, which must hold the tested revision. |

`ConvertTo-QuietScriptsMutationMarkdown` shows `partial` instead of a score in the rows of an outcome whose `Expected` is set, and leaves out of a survivor's line the function and operator a journal does not know.

`Get-QuietScriptsMutationOutcome` passes only when no reason is recorded. The reasons are:

| Reason | Condition |
| --- | --- |
| `no report` | PSMutant wrote no report. |
| `mode <mode>` | The run was `Partial` (deadline) or `Changed`, not a full run. |
| `<Name> <score>, <n> survived` | A module has a survivor, or a score below 100 %. The survivors decide: before 0.10 PSMutant rounded a score to one decimal, so a module with one survivor among thousands of mutants showed `100 %`. |
| `unselected file <path>` | The report scores a file outside the selection. The comparison is case-sensitive. |
| `<n> stale equivalents` | Declared equivalents that no longer match a mutant. |
| `<n> runtime errors` | Mutants whose test run failed to start. |

`Get-QuietScriptsMutationJournalOutcome` reads each line as the JSON record of one PSMutant progress line (`Index`, `Total`, `Verdict`, `File`, `Line`, `Description`) and skips a line that does not parse, as the last one of a stopped worker may not. PSMutant names a file by its name only, so a record belongs to the selected module of that file name, compared case-sensitively. A `Killed` verdict (a timeout included) counts as killed, a `Survived` one as a survivor, any other as a mutant that did not compile or load. A survivor declared equivalent is counted in `Equivalent` only, as PSMutant leaves it out of the score: by a configuration key of the module that ends with `:<description>` (the journal holds no function), or by a `PSMutant-Equivalent` comment, in any case, with the same description among the comment and blank lines right above its line. Module rows have a null score; `Expected` is the total of the last record, 0 without one. Its reasons, in this order:

| Reason | Condition |
| --- | --- |
| `no report` | Always. |
| `stopped after <judged> of <expected> mutants: their verdicts come from mutants.jsonl, without a score` | Always. |
| `<Name>, <n> survived` | A module has a survivor. |
| `unselected file <name>` | A record names a file outside the selection, once per file. |
| `<n> mutants did not compile or load` | Records with another verdict. |

A selected module with no row passes with a null score: none of its mutants is on a line its tests run. So does a row with no mutant left once its declared equivalents are excluded, which PSMutant scores 0. Killed includes timed-out mutants, as in PSMutant. Uncovered mutants are counted, not scored: the coverage campaign judges those lines.

`Assert-QuietScriptMutationShards` reports these issues, joined by `; `:

| Issue | Condition |
| --- | --- |
| `ScriptMutationShardReportsMissing` | No result at all. |
| `ScriptMutationShardReportInvalid` | A result without `SchemaVersion` 1 or without `Modules`. |
| `ScriptMutationShardUnknown: <name>` | A module that the configuration does not list. |
| `ScriptMutationShardDuplicate: <name>` | A module named by two results. |
| `ScriptMutationShardStale: <name>` | A module without a `Files` row, or whose row names another file. |
| `ScriptMutationShardFailed: <name>` | A module in a result that did not pass: `Passed` is not the boolean `true`, or `State` is not `Success`. |
| `ScriptMutationShardMissing: <name>` | A required module that no result names, unless another issue already names it. |

## Dependencies

PowerShell and .NET only. It reads the parsed documents it is given, the `result.json` files below the directory given to `Read-QuietScriptMutationResults`, and the mutated sources whose inline declarations it checks.

## Side effects

None.

## Critical findings review

- `scripts/lib/ScriptMutationReport.psm1:61`: a score below 100 % with no survivor still fails. PSMutant cannot produce that today, since a timed-out mutant counts as killed. If a future version scores another status, the gate fails rather than passes.
- `scripts/lib/ScriptMutationReport.psm1:55`: the per-file row is matched on the exact path. A report produced on a case-insensitive file system with another casing fails as `unselected file`, which is the safe side.
- `scripts/lib/ScriptMutationReport.psm1:252`: `Missing` is suppressed when another issue names the module, so one bad batch does not report each of its modules twice.
- `Get-QuietScriptMutationSurvivors` trusts `WorkspaceRoot` to hold the tested revision: a `result.json` records none. After an edit that moves a line, an inline declaration no longer sits above the line that the result names, and the list is wrong. A line past the end of its source has no inline declaration, so its survivor is kept.
- `Get-QuietScriptsMutationOutcome` decides on PSMutant's counts, never on `Survivors`: a declaration that the listing misread could hide or add a line, not change the verdict.
- Test-coverage gap: none known. `test/scripts/unit/lib/ScriptMutationReport.Tests.ps1` covers every reason alone and together, the rounded score that hides a survivor, the declared equivalents left out of the survivors, the module without mutants, the Markdown escapes and missing counts in any culture, every issue of the shard check, the bounds of the result reader, and every survivor the listing keeps or leaves out.

## Verdict

Keep. Separating the judgement from the run lets the same rules serve the local run, the campaign report and the CI completeness check.

<!-- script-contract:begin -->
## Execution contract

Purpose: Formats a module score in the invariant culture ('87.5 %'), 'no mutant' for a module without one, or 'partial' for the row of a run that stopped before PSMutant's report, which has no score.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
