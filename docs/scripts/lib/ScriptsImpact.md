# ScriptsImpact.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsImpact.psm1`](../../../scripts/lib/ScriptsImpact.psm1)
<!-- script-source:end -->

## Purpose and usage

Test discovery reports relative paths with `/` as the directory separator on every host.

Chooses which script tests and mutation targets must run after a change below `scripts/` or `test/scripts/`. Without it, every such change would rerun the whole script test suite and every mutation batch.

```powershell
$impact=Get-QuietScriptsImpact -WorkspaceRoot . -ChangedPaths @('scripts/lib/CiPlanResults.psm1')
$impact.TestFiles        # unit/lib/CiPlanResults.Tests.ps1, unit/quality/Inventory.Tests.ps1, ...
$impact.MutationTargets  # CiPlanResults
$selection=Resolve-QuietScriptsCiSelection -WorkspaceRoot . -Scope scripts -Tests '["unit/lib/CiPlanResults.Tests.ps1"]' -Targets '["CiPlanResults"]'
```

[`New-CiImpactPlan.ps1`](../New-CiImpactPlan.md) calls `Get-QuietScriptsImpact` with the plan's `ScriptPaths` and `ScriptInputPaths` (see [`CiImpact.psm1`](CiImpact.md)). It writes the selection to the `script_tests` and `script_mutation_targets` outputs. The `script-selection` job of `tooling-ci.yml` validates them with `Resolve-QuietScriptsCiSelection`, which also deals the selected targets into the mutation jobs.

### Exported functions

| Function | Returns |
| --- | --- |
| `Get-QuietScriptsTestFiles -TestsRoot` | Every `*.Tests.ps1` under `unit/` and `integration/`, relative to the tests root, in ordinal order. |
| `Get-QuietScriptsImpact -WorkspaceRoot -ChangedPaths [-InputPaths] [-PreviousMutationConfig]` | `{SchemaVersion=1; AllTests; AllTargets; TestFiles; MutationTargets; Reasons}`. Files keep their discovery order and targets the order of `mutate`. Each reason is `{Selection; Name; Reason}`, where `Reason` reads `<path>: <code>`. |
| `Get-QuietScriptMutationBatches -Catalogue -Selected [-Count] [-Prefix]` | `Catalogue` takes the modules of `Read-QuietScriptMutationConfig`, with their `Name` and `Minutes`. One `{Name; Targets}` per batch that holds a selected target, in batch order. `Name` reads `batch-01`, `batch-02` and so on, or starts with another `Prefix`, a lower-case word; `Targets` keeps the configuration order. |
| `Test-QuietScriptsTestsRequireBuild -TestsRoot [-Kind] [-Path]` | `$true` when the tests of the kind (`Unit`, `Integration` or `All`), narrowed to the given files or directories, include one that declares `#ScriptsImpact: RequiresBuild`. A path that names no test selects nothing. A local container run of [Invoke-ScriptsTests.psm1](Invoke-ScriptsTests.md) skips its build when this is `$false`. |
| `Resolve-QuietScriptsCiSelection -WorkspaceRoot -Scope -Tests -Targets [-MutationBatchCount] [-WindowsMutationBatchCount] [-Workers]` | `{AllTests; TestFiles; MutationTargets; MutationBatches; WindowsMutationTargets; WindowsMutationBatches; RequiresBuild; TestWorkers}`. `TestWorkers` lists the requested worker counts, or 0 alone, the default of the test runner. Anything but distinct counts from 1 to 64 fails with `ScriptsCiWorkersInvalid`. `all` expands to every known test or target. `MutationBatches` is the result of `Get-QuietScriptMutationBatches` for the selected targets. `WindowsMutationTargets` holds those that `_windows` lists, and `WindowsMutationBatches` their batches. |

### Mutation batches

One batch is one `script-mutation` job of `tooling-ci.yml`, one PSMutant run with one incremental report cache. A target must therefore keep its batch from one run to the next, or its previous verdicts are in the cache of another job.

- The batch of a target depends on the configuration and `Count` (16 by default, 1 to 99). It never depends on the selection.
- The targets are dealt from the longest to the shortest by their `_minutes`, in `mutate` order when equal. Each goes to the batch with the fewest minutes so far, the first one when equal.
- A batch without a selected target is left out, so a partial selection starts fewer jobs.
- Appending a module at the end of `mutate` without `_minutes`, which counts for one minute, moves no other target. Changing a `_minutes`, or inserting or removing a module, can move others.
- The modules that `_windows` lists run in a second set of batches, on a Windows runner, besides their Linux batch. These batches are named `windows-01`, `windows-02` and so on. They are dealt by the same rules among these modules alone, two by default, so they move no Linux batch.

| Error | Cause |
| --- | --- |
| `ScriptMutationBatchTargetDuplicate` | A name is given twice in the configuration or the selection. |
| `ScriptMutationBatchTargetUnknown: <name>` | A selected name is not in the configuration. Names are compared with exact case. |

### Selection rules

A test file is selected when one of these holds:

| Reason | Condition |
| --- | --- |
| `TestChanged` | The test file itself changed. |
| `ReachesScript` | A changed script is in the closure of the file's references. The closure follows the references that [ScriptReferences.psm1](ScriptReferences.md) finds from the file and from the support modules that the file reaches: see [Support modules](#support-modules). It is evaluated backwards, once per plan: from each changed script to every test, support module, target module and script that names it, directly or through other scripts, with each file scanned once (`Get-QuietScriptReferences` with a shared cache). One closure per test file and per target took about 10 seconds; the backward walk keeps the same selection and reasons. |
| `ReadsEveryScript` | Any script changed, and the file declares `#ScriptsImpact: AllScripts` on a line of its own. Use this for inventories and analyzers, which read every script without importing them. |

A mutation target is selected (`ReachesTarget`) when a changed path is in one of these:

- its module closure;
- one of its unit test files;
- one of its `_inputs` globs, matched against the changed paths themselves (`Test-QuietScriptMutationInputMatch`), without walking the trees they name.

A change to `test/scripts/psmutant.config.json` is compared with its baseline text by `Compare-QuietScriptMutationConfig`. A module is edited when its `tests`, `_minutes`, `_inputs`, equivalents or place in `_windows` differ. Added or edited modules select their mutation batches and their unit tests with `MutationTargetChanged`. Whitespace and key order do not affect the comparison. The shared-input fallback applies if the baseline is missing or unreadable, if a module was removed, or if a key that is not one module's changed, such as `operators` or `thresholds`.

Some changes select everything, with the reason recorded:

| Reason | Change | Selects |
| --- | --- | --- |
| `DeletedScriptInput` | A changed path no longer exists. | Every test and every target. |
| `ScriptData` | A script file that is not `.ps1` or `.psm1`. | Every test and every target. |
| `SharedTestInput` | A test-root support, analyzer, settings or inventory file, or a PSMutant configuration change requiring the fallback. | Every test and every target. |
| `TestRunnerChanged` | A file in the closure of `Invoke-ScriptsTests.ps1`. | Every test and every target. |
| `MutationEngineChanged` | A file in the closure of `Invoke-ScriptsMutation.ps1`. | Every target. |
| `ScriptInputChanged` | A path given in `-InputPaths`. | Every test, and the targets whose `_inputs` match it. |

`-InputPaths` takes the changed files outside `scripts/` and `test/scripts/` that only the scripts and their tests read, such as a workflow that no pull request run executes or `.wsl/wsl.conf.tpl`: the `ScriptInputPaths` of the plan. No reference scan can tell which test reads such a file, so every test runs. A target is selected only when one of its `_inputs` globs matches the path. The reason names the first input path, unless an earlier reason of the table already selects every test. The paths pass the same safety check as `-ChangedPaths` (`ScriptsImpactPathInvalid`), and may lie anywhere in the repository.

Markdown paths select nothing.

#### Support modules

A module of `test/scripts/support/` lies outside `scripts/`, where the reference scan resolves no name, and some tests build its path at run time (`$name+'.psm1'`). So a test file or a support module reaches each support module whose file name, without the extension, its text holds, compared with exact case. The scripts that the support module names then belong to the closure of that test, and of the mutation targets that list it among their unit tests.

- A text that holds the word for another reason reaches the module too: the rule over-includes.
- A test that loads a support module without holding its name is not selected through it. Name the module in the test file.
- Before, every support module started every closure. A script that one fixture names then selected every test and all 18 mutation batches, as a change of the test runner. `CommitWorkspaceFixture.psm1`, which five integration tests load, names `Commit-Workspace.ps1`, and through it `New-CiImpactPlan.ps1` and `CiImpact.psm1`. A change of these two libraries and of `CiPlanResults.psm1` now selects 10 targets in 5 batches (measured on 2026-12-29 on the paths of pull request 10, against all 139 targets in 18 batches).
- A change of a support module itself still selects everything (`SharedTestInput`).

A test file that declares `#ScriptsImpact: RequiresBuild` drives the built quiet engine (for example `Start-QuietWorkBranch.Tests.ps1`). When such a file is selected, `RequiresBuild` is true, and `script-tests` builds Core and Git before it runs. The same rule decides whether a local container run builds the engine (`Test-QuietScriptsTestsRequireBuild`).

### Errors

| Error | Cause |
| --- | --- |
| `ScriptsImpactPathInvalid` | An empty path, NUL, a backslash, a rooted path or a `..` segment. |
| `ScriptsImpactPathOutsideScripts: <path>` | A path of `-ChangedPaths` outside the case-sensitive `scripts/` and `test/scripts/` prefixes. |
| `ToolingScopeInvalid` | A scope other than `full` or `scripts`. |
| `ToolingFullScopeSelectsAll` | Scope `full` with a selection other than `all`. |
| `ScriptsCiSelectionInvalid` | A selection that is neither `all` nor a JSON array of non-empty strings. |
| `ScriptsCiTestUnknown: <name>`, `ScriptsCiTargetUnknown: <name>` | A name outside the catalogue. Names match case-sensitively. |

## Dependencies and side effects

The module imports [`ScriptMutationConfig.psm1`](ScriptMutationConfig.md), which reads the PSMutant configuration and matches `_inputs` globs, and [`ScriptReferences.psm1`](ScriptReferences.md), which scans references. It only reads files: it writes nothing and starts no process.

## Critical review

- `scripts/lib/ScriptsImpact.psm1:40` parses the baseline as JSON data only. The comparison falls back to the shared-input selection if the baseline cannot be parsed, drops a module of the current configuration, or changes a key shared by every module.
- The selection is only as precise as the reference scan of [ScriptReferences.psm1](ScriptReferences.md). That scan follows quoted `<name>.ps1`/`<name>.psm1` literals and `Import-QuietTestLibrary` names. It over-includes rather than under-includes. A dependency built from a computed name is invisible to it, so a test file that needs it must name the file literally or declare `#ScriptsImpact: AllScripts`.
- Coverage is global, so a selective run is a partial run without coverage. Coverage is measured only when every test runs: the runner, a shared input or a manual `Tooling` dispatch.
- `test/scripts/unit/lib/ScriptsImpact.Tests.ps1` covers:
  - a fixture repository with a runner, an engine, targets with `_inputs`, quoted headers and a non-test file;
  - every reason;
  - configuration additions, edits, formatting changes, removals and an invalid baseline;
  - empty, unsafe and outside paths;
  - input paths, alone, with a changed script, with a matching `_inputs` glob and without one;
  - a script that a support module names: the tests that hold the name of the module, as a file name, as a name built at run time or through another support module, the targets of those tests, and no test that holds another name, the name in another case or none;
  - monotonicity and order invariance under a seeded property;
  - every `Resolve-QuietScriptsCiSelection` rejection, with fuzzed selections;
  - the Windows modules of a selection and their batches; alone targets, partial selections, every rejection, and a seeded property that no selection and no appended target moves a target to another batch.
- `test/scripts/integration/entrypoints/New-CiImpactPlan.Tests.ps1` checks the resulting plan outputs on a real git fixture.

## Verdict

The selection is conservative: whenever it cannot bound a change, it runs every test and every target. A manual `Tooling` dispatch of `companions-ci.yml` still runs the full campaign.

<!-- script-contract:begin -->
## Execution contract

Purpose: Lists the *.Tests.ps1 files under unit/ and integration/ of a tests root, relative to it with '/', in ordinal order.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
