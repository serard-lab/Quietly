# Invoke-WorkspaceChecks.ps1

<!-- script-source:begin -->
Source file: [`Invoke-WorkspaceChecks.ps1`](../../scripts/Invoke-WorkspaceChecks.ps1)
<!-- script-source:end -->

## Purpose and usage

Read-only by default. The ordered registry is used by standalone checks, Commit-Workspace and the `source-checks` job of companions-ci.yml, which runs it on every pull request and develop push, whatever changed. No other workflow started by those events runs it.

```powershell
./scripts/Invoke-WorkspaceChecks.ps1
./scripts/Invoke-WorkspaceChecks.ps1 -Check GitHubWorkflowDocs,ScriptShouldProcess
./scripts/Invoke-WorkspaceChecks.ps1 -SkipCheck Credits
```

Each check reports its duration: `Summary: <Name> = <State> in <seconds> s`, or `Summary: <Name> = Failed in <seconds> s` before the `Workspace check failed: <Name>; <message>` line, and each result object carries `Seconds`. The run ends with `Summary: workspace checks took <seconds> s`. A skipped check has no duration.

WorkspaceRoot selects the exact working tree or exported index snapshot. Check limits the registry selection; omitted runs all. SkipCheck reports an explicit Skipped result and never a successful check. Unknown names fail. Add future checks in the single registry, without duplicating their sequence in Commit-Workspace or YAML.

Use `-SyncGitHubWorkflowDocs` to regenerate the Mermaid graphs, workflow index and tracked map during the GitHubWorkflowDocs check. The check still requires the authored workflow documents and their source receipts to be current. `-WhatIf` reports `Preview` for this operation and leaves the generated files untouched.

### States under `-WhatIf`

The registry calls each check in its own session, so a check inherits the preview preference. `<State>` is then one of:

| State | Meaning |
| --- | --- |
| `Success` | the check inspected and returned its result object |
| `Preview` | the check returned no result object: it held its work back and proves nothing |
| `Failed` | the check inspected and threw its coded error |
| `Skipped` | `-SkipCheck` named it |

```powershell
./scripts/Invoke-WorkspaceChecks.ps1 -Check ScriptAnalyzer -WhatIf   # Summary: ScriptAnalyzer = Preview in 0 s
```

A result object is the evidence that a check ran. ScriptAnalyzer, ScriptsInventory and AgentInstructions return before any read under `-WhatIf` and are reported as `Preview`; every other check inspects in a preview too and keeps its state. Outside `-WhatIf` nothing holds a check back, and a check that returns without an error is a `Success`.

## Dependencies and side effects

Registry order: WorkspaceSolutions, CompanionWorkflows, ScriptLayout, PowerShellSources, PowerShellStrictness, TestCaseMetadata, ScriptsReadme, GitHubWorkflowDocs, ScriptShouldProcess, ScriptAnalyzer, ScriptsInventory, Resources, ScriptContracts, AgentInstructions, DevWorkflowDocs, DocsCredits, Credits. [DevWorkflowDocs](Sync-DevWorkflowDocs.md) fails when `docs/README-dev-workflow.md` is not what the description of the development flow generates, or when that description is not valid. [AgentInstructions](Test-AgentInstructions.md) validates the decomposition and the size limits of `AGENTS.md` and `.agents/*.md`; it only reads files and is not applicable to an isolated commit fixture. [ScriptAnalyzer](Test-ScriptAnalysis.md) runs the pinned PSScriptAnalyzer against a shrink-only baseline; it may download the pinned analyzer and writes its per-file cache under `.cache/` of the trusted repository, never in the analyzed snapshot. [ScriptsInventory](Test-ScriptsInventory.md) fails when a `scripts/lib` export is named by no script test and is missing from the shrink-only legacy list; it only reads files. PowerShellSources shares the Tooling syntax/function-help assertion without executing inspected code. It runs during commit preview and against the exported prepared index with NoAll. ScriptLayout retains its separate scripts/library structural checks. TestCaseMetadata statically validates the complete discovered companion catalogues and their optional guards/policies without running cases or loading a product engine. Documentation checks validate by default. Guarded parser preparation may write prerequisite resource/cache files. NoSyncChecks retains the source, classification and safety checks; generic SkipCheck explicitly reports any omission.

## Critical review

- scripts/Invoke-WorkspaceChecks.ps1:24 is the shared extension point. Compatibility No* switches in Commit-Workspace map to SkipCheck names; new generic checks run by default.
- Fails at the first failed gate, retaining its error. Skips and previews are explicit and cannot be used as release qualification evidence.
- scripts/Invoke-WorkspaceChecks.ps1:66 reads a missing result under `-WhatIf` as a preview. The rule is conservative: a check that inspected but returned nothing would be reported as `Preview` too, so every registered check returns a result when it ran. [Sync-WorkspaceSolutions.ps1](Sync-WorkspaceSolutions.md) and [Sync-CompanionWorkflows.ps1](Sync-CompanionWorkflows.md) return one for that reason.
- Known gap: a preview does not run the three checks that guard their whole body, at scripts/Test-ScriptAnalysis.ps1:19, scripts/Test-ScriptsInventory.ps1:13 and scripts/Test-AgentInstructions.ps1:15. Only a run without `-WhatIf` proves them. ScriptAnalyzer may download its tool and writes a cache, which a preview must hold back; the two others only read and could inspect in a preview, as [Test-PowerShellStrictness.ps1](Test-PowerShellStrictness.md) does.
- `test/scripts/integration/entrypoints/Invoke-WorkspaceChecks.Tests.ps1` covers skip reporting, unknown names and the states under `-WhatIf`: `Preview` for each of the three checks, also when `pwsh -File` starts the registry, `Success` for a check that inspects, and `Failed` for one that finds a violation. `Sync-GitHubWorkflowsReadme.Tests.ps1` runs the real GitHubWorkflowDocs gate on a fixture; `Commit-Workspace.Tests.ps1` runs the registry on staged indexes, preserves index, WhatIf and commit-once boundaries, and compares the state of all sixteen checks of a commit preview.

## Verdict

The shared registry validates the selected contracts, applies workflow documentation generation only when explicitly selected, and never reports as a success a check that a preview held back.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Runs the shared ordered check registry used by standalone validation, GitHub and commit preparation.

Boundary: **ReadOnly**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/Invoke-WorkspaceChecks.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
