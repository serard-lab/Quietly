# Companion layout and selective CI

## Source tree and solutions

All product and test groups live below the repository's src directory:

~~~text
Quietly.slnx
Directory.Build.props
Directory.Packages.props
global.json
src/
  Core/
    Core.slnx
    src/Quietly/
    test/Quietly.Tests/
  Git/
    Git.slnx
    src/Quietly.Git/
    test/Quietly.Git.Tests/
  Vagrant/
    Vagrant.slnx
    src/Quietly.Vagrant/
    test/Quietly.Vagrant.Tests/
test/scripts/
~~~

Every group under src is a product companion. The tests and mutants of the repository
automation (`scripts/`) live under `test/scripts`, outside every product group: see
[script tests](../test/scripts/README.md).

Module names, GUIDs and Gallery identities do not depend on directory locations.
PrivateData.Quietly.SolutionGroup associates each inert manifest with its group.
A group can contain several source modules and several test modules. Register every
test runner in build/companions.yaml; runners declaring the same group are selected
together when that product group is qualified. Module RequiredModules still controls
technical dependency order, and BuildProjects declares compiled distributions.

The global and local solutions reference the same files. CSharp projects are Project
entries; PowerShell scripts, modules, manifests and Markdown are File entries.
No artificial CSharp wrapper is required for a PowerShell-only module.

~~~powershell
./scripts/Sync-WorkspaceSolutions.ps1
./scripts/Sync-WorkspaceSolutions.ps1 -Apply -WhatIf
./scripts/Sync-WorkspaceSolutions.ps1 -Apply
~~~

## Shared product CI and automatic selection

GitHub workflow files remain under the root .github/workflows directory:

| Group | CI engine | Solution |
|---|---|---|
| Core | ci.yml | src/Core/Core.slnx |
| Git | ci.yml | src/Git/Git.slnx |
| Vagrant | ci.yml | src/Vagrant/Vagrant.slnx |

The planner supplies product profiles to the shared CI matrix from the companion catalogue.
For a manual product smoke or build, use `ci.yml` with `suite`, `qualification_mode` and
`run_tooling=false`. The run compiles once, in its own `build` job. A group without a companion profile is rejected (`CompanionCiProfileMissing`).

A change limited to repository scripts (`scripts/**`, `test/scripts/**`) runs only the script tests and
script mutation targets it reaches, through
[ScriptsImpact.psm1](scripts/lib/ScriptsImpact.md). A manual run of companions-ci.yml takes a `suites`
input (default `all`):
- companion names qualify those companions with the same matrix;
- `Tooling` runs the full tooling workflow;
- `all` runs both.

This keeps product requirements readable while avoiding a caller tree containing
one unique reusable workflow for every future companion. GitHub limits such a tree
to 50 unique reusable workflows. The automatic matrix calls the same engine for
each selected profile instead.

See [PR options and scripted merge](README-pull-request-ci.md) for the optional controls.

~~~powershell
./scripts/Sync-CompanionWorkflows.ps1
./scripts/Sync-CompanionWorkflows.ps1 -Apply -WhatIf
./scripts/Invoke-ComponentCheck.ps1 -Suite Git -QualificationMode smoke
~~~

## Impact rules and review evidence

The planner reads the complete no-rename diff, module declarations, CSharp project
references, package consumers and inherited build inputs. Central package XML is
compared semantically: changing an unused PackageVersion selects no product.
Direct package consumers and CSharp dependents determine affected projects.
Runtime dependency edges select short integration smokes rather than every
dependent's complete campaign.

| Changed input | Full qualification | Additional work |
|---|---|---|
| Git implementation | Git | Required technical dependencies |
| Core implementation | Core | Git/Vagrant integration smokes |
| Git and Vagrant | Git and Vagrant | Union of their technical dependencies |
| Spectre.Console central version | Core | Compiled Core consumers and dependent smokes |
| Unused central package entry | None | Source/layout checks |
| Shared compiler/SDK input | Its consumers | Required dependent smokes |
| Declared shared input (action, image recipe, pin) | All registered product groups | Tooling, with an explicit reason |
| File removed with its module below `src/<Companion>/` | That companion, and smokes of its dependents | None |
| File removed below `src/<group>/`, outside every companion | All registered product groups | Tooling, with an explicit reason |
| File that only scripts and their tests read | None | Every script test |
| Path that no rule names | None: the plan fails with `CiImpactPathUnclassified` | The rule is added to the planner |

The planning check publishes impact.md and plan.json. Every reason identifies the
changed input, package where applicable, consumer project/module, companion and
requested action. No product job compiles these projects: the one Windows build of
the run does, and build_projects_json only distinguishes the results a pull request may reuse.

Literal imports and references are inspected directly. Property-based references
and explicit imports use evaluation-only MSBuild queries without executing targets.
Conditions are retained conservatively across supported target environments;
unresolved evaluation widens the plan with its named reason. Arbitrary custom
target side effects are not inferred from XML alone.
Transitive central pinning without a proven resolved consumer graph conservatively
selects importers; such a package is never silently classified as unused.

## Shared Linux image production

The plan emits `image_suites` for product qualification and ReadyToRun. The `images` job of `companions-ci.yml` prepares these chains once per native RID and publishes a run-scoped bundle. The product and ReadyToRun jobs wait for that producer and load their image from the bundle. Standalone workflows call the same producer. Trusted upstream develop runs can also publish missing GHCR cache entries. [Linux CI images](ci/linux-images.md)

Image participation per companion is `none` or `overlay` (see
[Add a companion](README-add-companion.md)). Test files under `test/scripts/` select the
tooling workflow only.

The final Quietly required CI check always runs, including documentation-only PRs.
It requires successful planning, source/layout checks and every selected campaign.
Missing, cancelled, failed or wrongly skipped jobs reject the result. This exact
check name is also consumed by the release facade.

## Build configuration and caches

Root Directory.Build.props, Directory.Packages.props, global.json and NuGet
configuration provide the common policy. A local Directory file must explicitly
import the parent policy when inheritance is intended; a nearby file does not
automatically merge every ancestor's declarations.

Cache keys include selected compiled closures, effective package declarations,
build-policy sources, SDK pin, configuration mode and target RID. Raw package-file
provenance is retained separately from the effective dependency hash. Local
inherited inputs and explicit literal imports remain part of freshness validation.

Cache restoration alone is not evidence: payload hashes, source fingerprints,
configuration and requested ReadyToRun slots are checked. ReuseVerifiedBuild
rebuilds stale distributions and explicit affected projects without republishing
unaffected outputs. Missing dependencies on a cold runner still require preparation.
Unpublished projects can be passed explicitly with Build-Workspace -Project.

Verified binary reuse still restores the complete selected solution before returning or narrowing
compilation. Cold runners have no intermediate `project.assets.json` files in the binary cache;
container staging needs these assets to transfer the package closure into its networkless guest.
A documentation-only rebuild must therefore retain the cached product projects in the restore graph,
while compilation remains limited to stale or unpublished projects. Restore failure blocks reuse.

~~~powershell
./scripts/Build-Workspace.ps1 -Suite Git -RuntimeIdentifier win-x64 -ReuseVerifiedBuild
./scripts/Build-Workspace.ps1 -SolutionOnly
~~~

## Qualification and maintenance

~~~powershell
./scripts/Invoke-WorkspaceChecks.ps1
./scripts/Invoke-ScriptsTests.ps1 -Path 'unit/lib/WorkspaceLayout.Tests.ps1','unit/lib/WorkspaceSolutions.Tests.ps1','unit/lib/CiImpact.Tests.ps1'
./scripts/Invoke-WorkspaceCi.ps1 -Suite CompanionSmoke -SmokeSuitesJson '["Core","Git","Vagrant"]' -SkipBuild
~~~

Local suites retain their dedicated visible monitor and saved terminal reports.
The `test/scripts` Pester tests cover selection, XML properties/malformed inputs,
generation previews and multiple modules per group; PSMutant judges their libraries.
Smokes check actual imports and native integration, and are recorded as smokes.

Source policy changes require their affected regression/property/fuzz/mutation
campaigns. A selective success does not establish global or publication
qualification. Publication retains the exact-revision, current-run All evidence
and explicit tag requirements.

Workflow documentation remains authored and reviewed. No workflow is generated from
the companion catalogue, and the graph generator does not refresh source-SHA review
receipts. After reviewing the matching document, regenerate the workflow graphs/index
and run the shared gates.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
