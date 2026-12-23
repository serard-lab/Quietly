# CiImpact.psm1

<!-- script-source:begin -->
Source file: [`lib/CiImpact.psm1`](../../../scripts/lib/CiImpact.psm1)
<!-- script-source:end -->

Exports `Get-QuietCiImpact`, `Get-QuietCiDispatchImpact`, `Test-QuietDevelopReceipt` and `Add-QuietCiPullRequestSelection`.

`Add-QuietCiPullRequestSelection` adds checked options to the diff-based plan. Each selected performance option adds its own unprofiled companion test campaign, independently of the mutation and profiling choices. It resolves companion names through `Get-QuietCompanions` and uses one profiled mutation pass when both options select the same companion. The script mutation cache checkbox sets `ScriptMutationNoInputCache` for selected targets. The script test worker checkboxes fill `ScriptTestWorkers` with their counts. **Renew images caches** sets `RenewImageCaches` and adds a Linux image preparation reason.

Get-QuietCiImpact reads the validated YAML suite catalogue. Companion changes select all suites whose transitive requirements include that product. Core production changes select Core and smoke its dependents; changes limited to a companion's tests select that suite without dependent runtime smokes. Shared or unknown changes select All plus tooling. Multiple affected suites share one matrix. Existing FrenchExDev application modules consume Core and separate executable companions; application membership does not qualify a CLI handler.

Test-QuietDevelopReceipt requires explicit booleans, exact tree/run/attempt identities and successful required Windows, Linux, performance, tooling and mutation outcomes, and an empty `ReusedResults` array: a pull request receipt that reused an earlier result is never develop evidence. Missing fields fail closed.

The root and nested `.gitignore` files appear in `ChangedPaths` and have no effect on CI selection.

Editor and search settings also appear in `ChangedPaths` and select nothing: any file below the root `.vscode/` directory, the root `.ignore` file and a root `*.code-workspace` file. No build, test or check reads them. The match is case-sensitive and limited to the repository root: `.VSCODE/`, `build/.ignore` or `src/Core/.vscode/` keep the rule of their own location.

## Companion automation selects its companion

A change below `src/<Companion>/scripts/`, where `<Companion>` is a companion declared in `build/companions.yaml` with its exact case, fully qualifies that companion and records the reason `CompanionAutomationChanged`. It selects no other companion, no dependent smoke, no build project and no tooling campaign: this automation is exercised by the companion's own suite (for example `GitCommandReference.Tests.ps1` for `src/Git/scripts/`) and is never loaded by a dependent. A `.cs` or `.csproj` file there, and the same directory under a group that is not a companion (`src/Tooling/scripts/`), keep the conservative full plan.

C# changes match the owning project directory and its descendants using the graph's slash-separated repository paths on Windows and Linux. Directories that only share the same name prefix are excluded.

## Repository scripts select only their script tests

A change below the exact, case-sensitive `scripts/` or `test/scripts/` prefix selects no product suite, smoke, image or tooling campaign. The plan lists it in `ScriptPaths` instead. [`New-CiImpactPlan.ps1`](../New-CiImpactPlan.md) then asks [`ScriptsImpact.psm1`](ScriptsImpact.md) which script test files and script mutation targets those paths reach, and only those run.

Repository scripts never ship in a companion product. So a change to a CI library, an entry point or a run profile no longer qualifies every companion, Core without Git or the run profiles on a pull request or a develop push. To qualify them after such a change, run `companions-ci.yml` manually (see below).

Look-alike paths never inherit this scope: `Scripts/`, `scriptsx/`, `Test/scripts/` and `test/scriptsx/` keep the conservative full plan, and `src/<Companion>/scripts/` belongs to its companion (see above). Combining a tooling path with a product or shared path unions both requirements, independently of path order.

The `scripts-docs-check` and `sync-credits-check` workflows run their own path-filtered checks; edits to their manual apply workflows also do not select product suites or the full tooling campaign. Other unrecognized workflow or shared inputs keep the conservative full plan.

Tests:
- `test/scripts/unit/lib/CiImpact.Tests.ps1` exercises generated profile names, look-alike prefixes, mixed scopes and path rejection; PSMutant judges it;
- `test/scripts/unit/lib/CiImpact.Tests.ps1` covers these rows, the neutrality of editor settings, companion automation and its look-alikes, monotonicity, order invariance and path fuzzing.

## Manual dispatch

`Get-QuietCiDispatchImpact -Suite` builds the plan of a manual `companions-ci.yml` run without reading a diff. Its input is a list of companion names or `Tooling`, as items or comma-separated, matched without case, or `all`.
- **Selection:** each requested companion is fully qualified, in catalogue order. Unselected companions that depend on one are smoked. `Tooling` selects the full tooling workflow: Core without Git, the run profiles, every script test with coverage and every script mutation target. `all` selects every companion and the full tooling.
- **Plan shape:** `RunProducts` is true when a companion is selected; `RunTooling` is true for `Tooling` or `all`. `Suite` is the single companion, `Selected` or `None`. `ConservativeFull` is false. `ChangedPaths`, `BuildProjects` and `ScriptPaths` are empty.
- **Reasons:** each full suite, and the tooling, records `workflow_dispatch|ManualDispatch`.
- **Errors:** an empty or blank selection fails with `CiDispatchSuiteRequired`. An unknown name fails with `CiDispatchSuiteUnknown: <name>`; no prefix or wildcard is accepted.

The unit tests cover generated catalogues, spellings, duplicates, both input forms and every rejection.

## Critical review and verdict

scripts/lib/CiImpact.psm1:1 favors a conservative full matrix over guessed dependencies. The caller supplies a complete no-rename diff. Companion manifests determine build closure; the YAML determines qualification/image requirements. Tests exercise known scopes, unknown paths, compound scopes, malformed paths, every required receipt field and stale identities. Hosted API and cache transfer behavior still require GitHub execution.

<!-- script-contract:begin -->
## Execution contract

Purpose: Separates affected builds, full qualification and dependent smokes from complete old/new changed paths.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/CiImpact.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
