---
kind: scope
scopes: src/**, Quietly.slnx, scripts/lib/WorkspaceProjects.psm1, scripts/Build-Workspace.ps1
facets: architecture, rac, ci
---
# Monorepo projects, layout and build

Contract: [workspace projects](../docs/README-workspace-projects.md). Adding one: [add-companion](add-companion.md). Handler code: [companions](companions.md).

## One repository

- One public repository: `serard-lab/Quietly`. Keep discovered module directories as projects.
- Never create a child repository or an independent module history.
- The migration preserved the four former local Git directories under the ignored `artifacts/monorepo-migration`. Never delete that archive or restore nested Git metadata during routine builds.

## Words

| Word | Means |
| --- | --- |
| business module | a product module that users install: `Core`, `Git`, `Vagrant` |
| companion | a business module that teaches Core one native tool: `Git`, `Vagrant`. `build/companions.yaml` also lists Core and the workflow modules under that key |
| workflow module | `Workflow`, the generic workflow-as-code engine, and `DevWorkflow`, the [development flow](../docs/README-dev-workflow.md) of this repository. They teach Core no native tool |
| test companion | the `.Tests` project that holds the fixtures and assertions of one business module |
| suite | what a launcher runs: `Core`, `Git`, `Vagrant`, `Workflow` or `DevWorkflow`, each from its test companion, or `All` |
| group | the directory `src/<Group>` and its solution |
| upstream, original repository | `serard-lab/Quietly`, as opposed to a fork |
| delivery branch | `develop` |

## Projects

| Project | Owns | Depends on |
| --- | --- | --- |
| `Core` | facade, engine, runtime catalogue, native bridges | |
| `Core.Tests` | its C# and PowerShell assertions | Core |
| `Git` | Git business handlers | Core |
| `Git.Tests` | Git assertions | Git, Core.Tests |
| `Vagrant` | pure PowerShell consumer | Core |
| `Vagrant.Tests` | Vagrant fixtures | Vagrant, Core.Tests |
| `Workflow` | workflow engine, pure PowerShell | Core |
| `Workflow.Tests` | workflow engine assertions | Workflow |
| `DevWorkflow` | the flow of this repository | Core, Git, Workflow |
| `DevWorkflow.Tests` | flow assertions on a fixture repository | DevWorkflow |

- Business modules contain no tests. Put fixtures and assertions in their companion project.
- Core tests stay independent of the real Git business module.
- `All` is an execution mode, never a module. It includes every suite, runs Core first, and covers release validation through the shared workflow.

## Discovery

- `scripts/lib/WorkspaceProjects.psm1` discovers project manifests and their dependency order. It reads manifests as inert data.
- The host and container launchers build `Suite` validation and completion dynamically from the declared test companions.
- Each companion declares its own `.psm1` metadata and manifest `TestCatalogue`/`TestExecution` policy. Shared infrastructure discovers and validates it without importing product code.
- `Get-QuietWorkspacePackages` separates explicit public-package eligibility from local source and test archives. Tests are always excluded; an undeclared business module is non-publishable by default.

## Layout

```text
src/<Group>/src/<Module>      business module
src/<Group>/test/<Module>     its test companion
src/<Group>/<Group>.slnx      generated solution of the group
Quietly.slnx                  aggregates every group
```

- A group may hold several source modules and several registered test suites.
- `SolutionGroup` identifies ownership independently of module names.

```powershell
pwsh -NoProfile -File scripts/Sync-WorkspaceSolutions.ps1 # verify or regenerate solution declarations
pwsh -NoProfile -File scripts/Sync-CompanionWorkflows.ps1 # verify or regenerate companion workflows
```

## Build (RAC-BUILD-001)

- Local and GitHub CI use `Build-Workspace.ps1`: compile `Quietly.slnx` once, then prepare portable distributions with `dotnet publish --no-build`.
- `Get-QuietWorkspaceBuildProjects` derives project, framework and output values from inert `PrivateData.Quietly.BuildProjects` declarations. Build and binary identity consume the same function.
- A new consumer declares its compiled outputs and joins the solution, without editing a launcher list. A pure PowerShell consumer needs no compiled declaration.

```powershell
PrivateData = @{ Quietly = @{ BuildProjects = @(@{ Project = 'engine/Quietly.Engine.csproj'; Outputs = @{ 'net11.0' = 'lib/engine' } }) } }
```

- A change to the build keeps what it guarantees today: the per-RID and ReadyToRun publications, the integrity receipts, warnings as errors, the container inputs, the stop at the first failure, and a `-WhatIf` that writes nothing.
- Companion properties, malformed declarations and mutations verify the contract. Local evidence never substitutes for the hosted matrix.

## A new business module is complete when

1. Its manifest declares its test companion and, if compiled, its build projects.
2. It ships `LICENSE_CREDITS.md`: see [credits](credits.md).
3. The solutions and companion workflows are regenerated.
4. Its CI image policy is declared: see [ci-images](ci-images.md).
