# Get-ScriptMutationSurvivors.ps1

<!-- script-source:begin -->
Source file: [`Get-ScriptMutationSurvivors.ps1`](../../scripts/Get-ScriptMutationSurvivors.ps1)
<!-- script-source:end -->

## Purpose and usage

Lists the surviving script mutants that the mutation gate counts in a failed CI run, so that each one can be killed with a test or declared equivalent. It gathers the survivors of every batch in one list. The `result.json` of an earlier revision also lists the declared equivalents, which the gate does not count; this script leaves them out.

```powershell
gh run download <run-id> -R <owner>/<repository> -p '*script-mutation*' -D ./.claude_tmp/mutation
./scripts/Get-ScriptMutationSurvivors.ps1 -ReportRoot ./.claude_tmp/mutation | Format-Table File,Line,Operator,Description
```

| Options | Behavior |
| --- | --- |
| `ReportRoot` | Downloaded batch artifacts. Every `result.json` below it is read, in path order; the other files are ignored. A missing directory lists nothing. |
| `WorkspaceRoot` | Checkout of the revision the batches tested. It supplies the configuration and the inline declarations. Defaults to the parent of `scripts/`. |
| `ConfigPath` | PSMutant configuration, validated by [ScriptMutationConfig.psm1](lib/ScriptMutationConfig.md). Defaults to `<workspace>/test/scripts/psmutant.config.json`. |

It returns one `{File, Line, Function, Operator, Description}` object per counted survivor, sorted by file, then line. A survivor is left out when the configuration declares its description for its module, or when a `PSMutant-Equivalent` comment right above its line does: `Test-QuietScriptsMutationEquivalent` decides, as the gate does. A survivor of a file outside the configuration is kept. A mutant that survives on both hosts, in a module that CI also mutates on Windows, appears twice: once per batch. A `result.json` over 4 MiB, a link, or a file that is not UTF-8 JSON fails with `ScriptMutationShardReportInvalid`.

## Dependencies and side effects

Imports `lib/ScriptMutationConfig.psm1` and `lib/ScriptMutationReport.psm1` (`Read-QuietScriptMutationResults`, `Get-QuietScriptMutationSurvivors`). It reads the configuration, the bounded results and the mutated sources. It writes nothing, starts no process and uses no network. `-WhatIf` returns before any import or read.

## Critical review and verdict

- **Tested revision.** A `result.json` records no revision, so the inline declarations come from `WorkspaceRoot`. Run it on a checkout of the tested commit: once a later edit moves a line, a declaration no longer sits right above the line that the result names, and the list is wrong.
- **Same rule as the gate.** The equivalence test is the gate's own function, not a copy. A configuration key matches on the module and the description, whatever its function, as in the gate.
- **Downloads only.** The script reads what is on disk. Which run and which batches to download stays with the caller.

Tests:

- `test/scripts/unit/lib/ScriptMutationReport.Tests.ps1`: the path order, the ignored files, a missing root, the 4 MiB boundary, a result that is not JSON, not UTF-8 or a link, the survivors declared by configuration or inline, an unconfigured file, and absent or null results and survivors.
- `test/scripts/integration/entrypoints/Get-ScriptMutationSurvivors.Tests.ps1`, on a fixture configuration: the counted survivors only, nothing when every survivor is declared, a result that is not JSON, and a run or `-WhatIf` that writes nothing.

<!-- script-contract:begin -->
## Execution contract

Purpose: Lists the surviving script mutants that the mutation gate counts in downloaded CI batch artifacts, without the declared equivalents.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
