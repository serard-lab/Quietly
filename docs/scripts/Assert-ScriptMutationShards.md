# Assert-ScriptMutationShards.ps1

<!-- script-source:begin -->
Source file: [`Assert-ScriptMutationShards.ps1`](../../scripts/Assert-ScriptMutationShards.ps1)
<!-- script-source:end -->

## Purpose and usage

Accepts the script mutation campaign only when the CI batches together cover every selected module once, and each batch passed. The `script-mutation-complete` job of [tooling-ci.yml](../ci/github/script-tooling-ci.md) runs it after the `script-mutation` matrix, once for the Linux batches and once more for the Windows ones when the selection has any: a module mutated on both hosts has two results, which one call would refuse as a duplicate. Each batch runs [Invoke-ScriptsMutation](Invoke-ScriptsMutation.md) on a few modules and leaves a `result.json`.

```powershell
./scripts/Assert-ScriptMutationShards.ps1 -ReportRoot ./artifacts/script-mutation-shards/linux -OutputPath ./artifacts/script-mutation-complete/receipt.json -Target RunLog,RunFormat
```

| Options | Behavior |
| --- | --- |
| `ReportRoot` | Downloaded batch artifacts. Every `result.json` below it is read, in path order; PSMutant's `report.json` and the other files are ignored. A missing directory counts as no result. |
| `OutputPath` | New completion receipt. An existing file fails with `ScriptMutationCompletionReceiptExists`. |
| `WorkspaceRoot` | Checkout that supplies the authoritative configuration. Defaults to the parent of `scripts/`. |
| `ConfigPath` | PSMutant configuration, validated by [ScriptMutationConfig.psm1](lib/ScriptMutationConfig.md). Defaults to `<workspace>/test/scripts/psmutant.config.json`. |
| `Target` | Selected module names, as a list or comma-separated. Only their batches are required, and a result for any other module is `ScriptMutationShardUnknown`. An empty selection fails with `ScriptMutationTargetSelectionEmpty`, and a name outside the configuration (case-sensitive) with `ScriptMutationTargetUnknown: <name>`. Omitted, every configured module is required. |

`Read-QuietScriptMutationResults` reads them: a `result.json` over 4 MiB, a reparse point, or a file that is not UTF-8 JSON fails with `ScriptMutationShardReportInvalid`. The results are then checked by `Assert-QuietScriptMutationShards` ([ScriptMutationReport.psm1](lib/ScriptMutationReport.md)). It reports every issue together in one error, separated by semicolons: no result, an invalid result, an unknown, duplicate, stale, failed or missing module.

The receipt is `{SchemaVersion=1, Passed=true, Targets=[{Name, File, Score, Total, Killed, Survived, TimedOut}]}`, in configuration order.

## Dependencies and side effects

Imports `lib/ScriptMutationConfig.psm1` and `lib/ScriptMutationReport.psm1`. It reads the configuration and the bounded results, and writes the receipt only after every check passes. `-WhatIf` returns before any import, read, directory or write. No process, network access or publication occurs.

## Critical review and verdict

- **Current results only.** The workflow downloads only the artifacts named for the current SHA and attempt. A batch that fails, times out or is cancelled therefore cannot be replaced by an older result.
- **Exact union.** The union of the batches must be exactly the configured modules, or the selected ones: the workflow passes the modules that `script-selection` expanded.
- **Passing batch.** A batch passes only with `Passed` the boolean `true` and the worker state `Success`. So a partial, crashed or timed-out run, or one with a single survivor, fails its modules.
- **Reused verdicts.** A module whose verdicts PSMutant reused from the cached report is accepted like any other. PSMutant's key covers the file, its tests and the scripts they run, and the driver drops the cached report when an `_inputs` file changed.
- **Batch jobs.** The success of each batch job is also required separately, through `ScriptMutationShardJobsRequired` in the workflow.

Tests:

- `test/scripts/unit/lib/ScriptMutationReport.Tests.ps1`: the receipt in configuration order, a module without mutants, and every issue.
- `test/scripts/integration/entrypoints/Assert-ScriptMutationShards.Tests.ps1`, on a fixture configuration:
  - the receipt, with PSMutant's `report.json` ignored;
  - each rejection, which writes no receipt, a result that is not JSON included;
  - a `-Target` selection, with the rejections specific to a selection;
  - an existing receipt refused;
  - `-WhatIf` reading and writing nothing.

<!-- script-contract:begin -->
## Execution contract

Purpose: Accepts the script mutation campaign only when the result.json files of the CI batches cover every selected module once, each batch passing.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
