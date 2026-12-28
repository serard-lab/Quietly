# ScriptMutationConfig.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptMutationConfig.psm1`](../../../scripts/lib/ScriptMutationConfig.psm1)
<!-- script-source:end -->

## Purpose

Reads [`test/scripts/psmutant.config.json`](../../../test/scripts/psmutant.config.json), the PSMutant configuration of the `scripts/lib` modules. It checks the configuration against the repository policy before any tool starts, derives the configuration of one run, and fingerprints the files outside `scripts` and `test/scripts` that a module's tests read. Used by [Invoke-ScriptsMutation.psm1](Invoke-ScriptsMutation.md), [Assert-ScriptMutationShards.ps1](../Assert-ScriptMutationShards.md) and [ScriptsImpact.psm1](ScriptsImpact.md), which selects and batches the modules for CI.

## Usage

```powershell
Import-Module ./scripts/lib/ScriptMutationConfig.psm1 -DisableNameChecking
$config  = Read-QuietScriptMutationConfig -Path ./test/scripts/psmutant.config.json -WorkspaceRoot .
$modules = Select-QuietScriptMutationModules -Config $config -Name RunLog,RunFormat
New-QuietScriptMutationRunConfig -Config $config -Modules $modules -ReportPath C:/run/report.json -Workers 4 -TimeoutSeconds 3600
Get-QuietScriptMutationInputsFingerprint -WorkspaceRoot . -Inputs $modules[0].Inputs
```

| Function | Behavior |
| --- | --- |
| `Get-QuietScriptMutationOperators` | The 14 PSMutant operators, in ordinal order. |
| `Read-QuietScriptMutationConfig` | Validates the file and returns `{Path, Document, Modules}`. Each module has `Name`, `Path`, `Module` (relative to `scripts/`), `ModulePath`, `UnitTestFiles` (relative to `test/scripts`), `Minutes`, `Inputs`, `Windows` (`$true` when `_windows` lists it) and `Equivalents`. |
| `Select-QuietScriptMutationModules` | The named modules in configuration order, every module for an empty list. An unknown name throws `ScriptMutationTargetUnknown: <name>`. |
| `New-QuietScriptMutationRunConfig` | The configuration PSMutant receives for one run: the selected `mutate`, `tests` and `equivalents`, plus `workers`, `reportPath` and `runTimeoutSeconds`. The `_` keys are left out. So is every equivalent of an unselected module, since PSMutant fails a run on a declaration that matches nothing. |
| `Test-QuietScriptMutationInputMatch` | Whether one repository-relative path matches a module's `_inputs`, without walking a directory. |
| `Get-QuietScriptMutationInputFiles` | The files `_inputs` names. `*` matches within a segment and `**` across segments. Each pattern walks only the directory before its first wildcard, and links are skipped. |
| `Get-QuietScriptMutationInputsFingerprint` | SHA-256 of the sorted patterns and of each matched file's relative path and content hash. |

`Read-QuietScriptMutationConfig` throws `ScriptMutationConfigMissing: <path>`, or `ScriptMutationConfigInvalid: <part>`, where the part is one of:

| Part | Rule |
| --- | --- |
| `syntax` | The file is a JSON object. |
| `mutate` | Distinct, existing `scripts/lib/<Name>.psm1` files. |
| `tests` | One entry per `mutate` file and no other. Each entry is a non-empty list of existing `test/scripts/unit/**/*.Tests.ps1` files. |
| `operators` | The 14 operators. |
| `coverage` | `coveredLinesOnly` is `true`. |
| `sandbox` | `sandboxSubtrees` is exactly `scripts`, `test/scripts`, `.wsl`. |
| `threshold` | `thresholds.break` is 100. |
| `equivalents` | Each key is `<mutate file>:<function>:<rest>`, and each proof is at least 20 characters. |
| `minutes` | `_minutes` keys are `mutate` files and values are whole numbers from 1 to 999. |
| `inputs` | `_inputs` keys are `mutate` files and values are distinct, non-empty lists of relative `/`-separated globs, with no `.` or `..` segment. |
| `windows` | `_windows` is a list of distinct `mutate` files. |

## Dependencies

Imports [ScriptReferences.psm1](ScriptReferences.md) for the link-skipping tree walk. Otherwise PowerShell and .NET only; it does not load PSMutant.

## Side effects

None. It reads the configuration and the files `_inputs` names, and writes nothing.

## Critical findings review

- `scripts/lib/ScriptMutationConfig.psm1:57`: JSON integers parse as `Int64`, and `-and` and `-or` share one precedence. Each range check therefore is its own script block; an earlier inline version accepted out-of-range values.
- `scripts/lib/ScriptMutationConfig.psm1:75`: the equivalents check reads the file from the key prefix. It does not check that the function and line still exist. PSMutant reports a key that matches no mutant as stale, and [ScriptMutationReport.psm1](ScriptMutationReport.md) fails the gate on it.
- `scripts/lib/ScriptMutationConfig.psm1:189`: `Test-QuietScriptMutationInputMatch` does not skip links, unlike the walk. It only matches a path that Git already reported as changed.
- Test-coverage gap: none known. `test/scripts/unit/lib/ScriptMutationConfig.Tests.ps1` covers every rejection part, the defaults, the order of the selection, the run configuration without metadata or foreign equivalents, the globs, and the fingerprint changes.

## Verdict

Keep. It is the one place that knows the repository's PSMutant policy, so a wrong configuration fails before tools are downloaded or a worker starts.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the 14 PSMutant operators that every mutation run of this repository applies, in ordinal order.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
