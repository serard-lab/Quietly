# CiImpact.psm1

<!-- script-source:begin -->
Source file: [`lib/CiImpact.psm1`](../../../scripts/lib/CiImpact.psm1)
<!-- script-source:end -->

Exports `Get-QuietCiImpact`, `Get-QuietCiDispatchImpact`, `Test-QuietDevelopReceipt` and `Add-QuietCiPullRequestSelection`.

`Add-QuietCiPullRequestSelection` adds checked options to the diff-based plan. Each selected performance option adds its own unprofiled companion test campaign, independently of the mutation and profiling choices. It resolves companion names through `Get-QuietCompanions` and uses one profiled mutation pass when both options select the same companion. The script mutation cache checkbox sets `ScriptMutationNoInputCache` for selected targets. The script test worker checkboxes fill `ScriptTestWorkers` with their counts. **Renew images caches** sets `RenewImageCaches` and adds a Linux image preparation reason.

Get-QuietCiImpact reads the validated YAML suite catalogue. Companion changes select all suites whose transitive requirements include that product. Core production changes select Core and smoke its dependents; changes limited to a companion's tests select that suite without dependent runtime smokes. A shared input selects All plus tooling, and a path that no rule names stops the plan (see [Every path falls under a rule](#every-path-falls-under-a-rule)). Multiple affected suites share one matrix. Existing FrenchExDev application modules consume Core and separate executable companions; application membership does not qualify a CLI handler.

Test-QuietDevelopReceipt requires explicit booleans, exact tree/run/attempt identities and successful required Windows, Linux, performance, tooling and mutation outcomes, and an empty `ReusedResults` array: a pull request receipt that reused an earlier result is never develop evidence. Missing fields fail closed.

The root and nested `.gitignore` files appear in `ChangedPaths` and have no effect on CI selection.

Editor, agent and search settings also appear in `ChangedPaths` and select nothing: any file below the root `.vscode/` or `.claude/` directory, the root `.ignore` file and a root `*.code-workspace` file. No build, test or check reads them. The match is case-sensitive and limited to the repository root: `.VSCODE/`, `.CLAUDE/`, `build/.ignore` or `src/Core/.vscode/` keep the rule of their own location, and stop the plan when it has none.

## Every path falls under a rule

`Get-QuietCiImpact` gives each changed path to the first rule that names it:

| Path | Selection | Reason or plan field |
| --- | --- | --- |
| `docs/**`, `icons/**`, any `*.md`, any `.gitignore`, the root editor and agent settings | nothing | none |
| `scripts/**`, `test/scripts/**` | the script tests and mutation targets they reach | `ScriptPaths` |
| `Directory.Packages.props`, `*.props`, `*.targets`, `global.json`, `NuGet.Config` | the projects that import them | `CentralPackageConsumer`, `InheritedBuildInput` and others |
| a file of a module of the catalogue | its companion, and smokes of its dependents | `SourceChanged` |
| `src/<Companion>/scripts/**` | that companion | `CompanionAutomationChanged` |
| `.github/workflows/<companion>-ci.yml` | that companion, and smokes of its dependents | none |
| `.github/workflows/tooling-ci.yml` | the full tooling | none |
| a workflow that a pull request run executes | every companion and every script test | `QualificationWorkflowChanged`, `WorkflowSuites`, `ScriptInputPaths` |
| any other workflow | every script test | `ScriptInputPaths` |
| a local action that only `linux-images.yml` uses in a pull request run | the Linux image preparation and every script test | `ImageActionChanged`, `ScriptInputPaths` |
| a local action that no workflow of a pull request run uses | every script test | `ScriptInputPaths` |
| any other local action | every companion and the full tooling | `SharedInputChanged` |
| `Quietly.slnx`, `src/<group>/<name>.slnx` | nothing | none |
| a script input | every script test | `ScriptInputPaths` |
| a shared input | every companion and the full tooling | `SharedInputChanged` |
| a removed file below `src/<Companion>/` that no module owns | that companion, and smokes of its dependents | `CompanionPathRemoved` |
| a removed file below another `src/<group>/` | every companion and the full tooling | `OrphanSourceRemoved` |
| anything else | the plan stops | `CiImpactPathUnclassified` |

**Workflows of a pull request run.** `companions-ci.yml` is the entry point of a pull request and of a develop push. The planner reads it in the checkout, then every workflow it calls with a job-level `uses: ./.github/workflows/<file>.yml` line, and so on. A workflow in that set runs in the pull request itself, so its change qualifies every companion again and records `QualificationWorkflowChanged`. `companions-ci.yml` is in the set even when the checkout does not hold it, and a called file that is missing calls nothing. A workflow outside the set is run by another event (a tag, a manual dispatch, a closed pull request): no job of the pull request executes it. A new workflow needs no rule.

**A workflow starts no mutation campaign.** A workflow file holds no code that a mutation campaign judges, so every workflow, in the set or not, joins `ScriptInputPaths`: every script test runs, since the script tests read the workflows, and a script mutation target runs only when a changed script reaches it or its `_inputs` name the workflow. `tooling-ci.yml`, the workflow of the tooling campaigns themselves, keeps the full tooling. `WorkflowSuites` names the companions that a workflow of the set selected and no other changed path did: nothing that their own campaigns read changed. [`New-CiImpactPlan.ps1`](../New-CiImpactPlan.md) starts no engine mutation when `Core` is one of them, and still measures the engine coverage. A source of Core, a shared input or the **Engine mutation testing** checkbox beside the workflow starts the campaign as before. Hosted run 52402500241 showed the earlier rule: one changed line of `companions-ci.yml` started the 18 script mutation batches, of which one had a changed module, and the 24 engine batches, each of which only restored the report of develop.

**Local actions.** A file below `.github/actions/` follows the workflows of a pull request run that use its action. `Get-QuietCiActionWorkflows` reads each of those workflows for the step lines `uses: ./.github/actions/<directory>`, quoted or not, then the `action.yml` or `action.yaml` of each used action for the actions it uses in turn: an action used through another one belongs to the same workflows. A changed file belongs to every used action whose directory holds it. `Get-QuietCiActionScope` then names the scope. `Shared`: a workflow other than `linux-images.yml` uses the action, so the path is a shared input as below. `Images`: `linux-images.yml` alone uses it. No product job runs the action, so the path selects no companion and no tooling: it sets `PrepareImages`, records `ImageActionChanged` for `Linux images`, and joins `ScriptInputPaths`, since the script tests read every action file. `None`: no workflow of a pull request run uses the action, and the path only joins `ScriptInputPaths`. The workflows and the actions are read once per plan, and only when a path below `.github/actions/` changed. A use that is written another way, such as an expression, is not seen: the action then reads as unused. Known limit: the image preparation calls `cache-ci-layers` only when it builds, so a run that restores the exact image archive prepares the images without running the changed action.

**Script inputs.** Files that only repository scripts and their tests read: `.github/dependabot.yml`, `.wsl/**`, `.container.local.yaml.example`, `build/development-workstation.lock.json`, `build/script-shouldprocess.json` and `build/vscode-extensions.json`. With the workflows and the local actions above they fill `ScriptInputPaths`. [`New-CiImpactPlan.ps1`](../New-CiImpactPlan.md) gives them to [`ScriptsImpact.psm1`](ScriptsImpact.md), which selects every script test, and the mutation targets whose declared `_inputs` match. No product, smoke or image is selected.

**Shared inputs.** Files that every qualification job reads, or whose readers are not traced one by one: a local action that a workflow other than `linux-images.yml` uses in a pull request run, `.github/containers/**`, `build-deps-powershell/**`, `tools-versions.<name>.lock`, `.gitattributes`, `.editorconfig`, `.container.yaml`, `LICENSE`, and in `build/` the files `companions.yaml`, `ci-images.lock.json`, `core-ci-packages.<rid>.lock`, `engine-mutation-times.json`, `powershell-hosts.lock.json`, `vagrant-installers.lock.json` and `zig.lock.json`. Each selects every companion and the full tooling, sets `ConservativeFull` and records one `SharedInputChanged` reason.

**Removed module paths.** A module that is removed or renamed leaves deleted files in the diff, below a directory that no module of the checkout owns any more, so the rule of module files cannot name them. The planner recognizes such a path by two facts: it lies below `src/<group>/`, and the checkout (`WorkspaceRoot`) no longer holds the file. When `<group>` is a companion of the catalogue, with its exact case, the path selects that companion and the smokes of its dependents, as a source change does, and records `CompanionPathRemoved`. Below any other group nothing in the checkout tells what read the file: the path selects every companion and the full tooling, sets `ConservativeFull` and records `OrphanSourceRemoved`. A removed file keeps the rule of its location when it has one: a file of a module that still exists is a `SourceChanged`, and `src/<Companion>/scripts/**` is companion automation. A file that the checkout still holds below `src/<group>/`, outside every module, stays unclassified, and so does a removed file outside `src/<group>/`.

**Anything else.** A path that no rule names throws `CiImpactPathUnclassified: <paths>`. The message lists the unclassified paths in ordinal order, the first twenty at most, then the count of the others as `(+N more)`. Nothing is planned and no output is written: the `plan` job fails, and so does the required check. The planner does not qualify everything by default, because a default hides the missing rule: add the path to the list it belongs to in `scripts/lib/CiImpact.psm1`, with a row in the table test of `CiImpact.Tests.ps1`. All matches are case-sensitive and anchored: `build/Companions.yaml`, `x/LICENSE` and `.github/workflows/nested/ci.yml` are unclassified.

## Companion automation selects its companion

A change below `src/<Companion>/scripts/`, where `<Companion>` is a companion declared in `build/companions.yaml` with its exact case, fully qualifies that companion and records the reason `CompanionAutomationChanged`. It selects no other companion, no dependent smoke, no build project and no tooling campaign: this automation is exercised by the companion's own suite (for example `GitCommandReference.Tests.ps1` for `src/Git/scripts/`) and is never loaded by a dependent. A `.cs` or `.csproj` file there that no module owns, and the same directory under a group that is not a companion (`src/Tooling/scripts/`), fall under no rule and stop the plan while the checkout holds them; once removed, they follow the rule of removed module paths.

C# changes match the owning project directory and its descendants using the graph's slash-separated repository paths on Windows and Linux. Directories that only share the same name prefix are excluded.

## Repository scripts select only their script tests

A change below the exact, case-sensitive `scripts/` or `test/scripts/` prefix selects no product suite, smoke, image or tooling campaign. The plan lists it in `ScriptPaths` instead. [`New-CiImpactPlan.ps1`](../New-CiImpactPlan.md) then asks [`ScriptsImpact.psm1`](ScriptsImpact.md) which script test files and script mutation targets those paths reach, and only those run.

Repository scripts never ship in a companion product. So a change to a CI library, an entry point or a run profile no longer qualifies every companion, Core without Git or the run profiles on a pull request or a develop push. To qualify them after such a change, run `companions-ci.yml` manually (see below).

Look-alike paths never inherit this scope: `Scripts/`, `scriptsx/`, `Test/scripts/` and `test/scriptsx/` fall under no rule and stop the plan, and `src/<Companion>/scripts/` belongs to its companion (see above). Combining a tooling path with a product or shared path unions both requirements, independently of path order.

Tests:
- `test/scripts/unit/lib/CiImpact.Tests.ps1` exercises generated profile names, look-alike prefixes, mixed scopes and path rejection; PSMutant judges it;
- it covers each row of the table above and the look-alikes of each list, the workflows that a pull request run executes (nested calls, a cycle, a commented call, a step that uses an action, a missing file), the companions that such a workflow alone selects (`WorkflowSuites`, beside a source, a shared input, a script and a second workflow), the unclassified error and its bound of twenty paths, the files removed below a companion, below another group and outside both, the neutrality of editor and agent settings, companion automation, monotonicity, order invariance and path fuzzing.

## Manual dispatch

`Get-QuietCiDispatchImpact -Suite` builds the plan of a manual `companions-ci.yml` run without reading a diff. Its input is a list of companion names or `Tooling`, as items or comma-separated, matched without case, or `all`.
- **Selection:** each requested companion is fully qualified, in catalogue order. Unselected companions that depend on one are smoked. `Tooling` selects the full tooling workflow: Core without Git, the run profiles, every script test with coverage and every script mutation target. `all` selects every companion and the full tooling.
- **Plan shape:** `RunProducts` is true when a companion is selected; `RunTooling` is true for `Tooling` or `all`. `Suite` is the single companion, `Selected` or `None`. `ConservativeFull` is false. `ChangedPaths`, `BuildProjects`, `ScriptPaths`, `ScriptInputPaths` and `WorkflowSuites` are empty, and `PrepareImages` is false.
- **Reasons:** each full suite, and the tooling, records `workflow_dispatch|ManualDispatch`.
- **Errors:** an empty or blank selection fails with `CiDispatchSuiteRequired`. An unknown name fails with `CiDispatchSuiteUnknown: <name>`; no prefix or wildcard is accepted.

The unit tests cover generated catalogues, spellings, duplicates, both input forms and every rejection.

## Critical review and verdict

scripts/lib/CiImpact.psm1:1 qualifies everything for a declared shared input and for a project that cannot be evaluated, and stops on a path that no rule names: it neither guesses a dependency nor hides a missing rule behind a full run. The caller supplies a complete no-rename diff. Companion manifests determine build closure; the YAML determines qualification/image requirements. Tests exercise known scopes, unclassified paths, compound scopes, malformed paths, every required receipt field and stale identities. Hosted API and cache transfer behavior still require GitHub execution.

- The two comparisons of the scope of a local action in `Get-QuietCiImpact` declare an equivalent mutant inline, both `-ceq -> -eq`: the scope is a literal of the module, `None`, `Images` or `Shared`, and no two of them differ by their case alone. Hosted run 52402500241 left these two mutants alive (batch 10, `CiImpact` at 99.7 %).
- A changed workflow of the pull request run no longer exercises the mutation jobs that it holds: a pull request that edits the `engine-mutation` job of `companions-ci.yml` checks **Engine mutation testing**, and one that edits how `ci.yml` or `companions-ci.yml` calls the tooling checks the **Scripts** mutation box, to run them before the merge.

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
