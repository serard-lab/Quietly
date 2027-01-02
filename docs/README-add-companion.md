# Add a Quietly companion

The automatic `All` path prepares one shared toolchain image per RID from the declared test requirements. Core's tests require Git even though the Core product does not depend on the Git module. Core validates first, then the other declared suites execute concurrently in separate processes inside the same runner/container. A fixture-only companion can keep `image: none`; adding a native tool requirement extends the shared image without introducing another workflow branch or build.

Use this guide to integrate a companion into the Quietly monorepo. For a module kept in your own project,
follow the [standalone module walkthrough](README-create-git-handler.md#load-the-handler-from-a-standalone-module).
Core owns process execution, streaming, hosting, lifecycle and bounded delivery. Keep tool-specific
argument binding, parsing, projections and version policy in the companion and its assertions in the test project.

This guide covers source integration, tests and CI. It does not authorize a push, image publication,
Gallery publication or release. A successful build or catalogue entry does not qualify a platform.

## Generate the source group

From the Quietly repository, supply the native tool's reviewed license references as UTF-8 Markdown.

~~~powershell
./scripts/New-QuietCompanion.ps1 -Name Packer -LicenseCreditsPath ./packer-credits.md -WhatIf
./scripts/New-QuietCompanion.ps1 -Name Packer -LicenseCreditsPath ./packer-credits.md
~~~

The script creates `companion/packer` from updated `develop`. Add `-WithCSharp` for a parser project targeting .NET 11. Use `-GitBranch packer-parser` to select a name or `-NoGitBranch` when already on a work branch. A module that teaches Core no native tool takes `-NoExecutable`. The initial suite checks module loading and the package starts with publication disabled. See the [generator reference](scripts/New-QuietCompanion.md).

## 1. Define the business boundary

Choose the supported commands, argument forms and tool versions. Describe the business objects
returned to callers and how native failures, incomplete streams and unsupported forms are reported.
A command inventory is separate from semantic support.

Use [Vagrant](../src/Vagrant/src/Quietly.Vagrant/README.md) as the pure PowerShell example and
[Git](../src/Git/src/Quietly.Git/README.md) for compiled parsers and a broader command catalogue.
See [companion modules](README-modules.md), [streaming](README-streaming.md) and
[PowerShell/C# boundaries](README-powershell-csharp-boundaries.md).

## 2. Add the product and test projects

Use a group with separate source and test directories:

~~~text
src/<Name>/
  <Name>.slnx
  src/Quietly.<Name>/
  test/Quietly.<Name>.Tests/
~~~

Keep product dependencies in the manifests' `RequiredModules`. Product modules contain no tests.
The product manifest's `PrivateData.Quietly` identifies its binary, test module and publication
eligibility. Test projects export their actual runner, following existing companions' summary and
progress contract. Imports must not rebuild, download dependencies or execute a native tool.

For a pure PowerShell companion, no compiled output is needed. For compiled code, add the project
to the companion group and regenerate its solutions. Declare its `PrivateData.Quietly.BuildProjects` outputs. The shared build and
binary identity checks consume the same declarations:
[compiled distributions](README-workspace-projects.md#compiled-distributions).

Stay in the monorepo. Do not create a child repository or an independent module history.

## 3. Implement and document the contracts

Register inert handlers on import. Reuse Core's execution and streaming APIs. Preserve exact native
argument vectors and keep only explicitly required business data. Do not add automatic raw-output
capture, output history, retries or implicit remote operations.

Start with the [Git handler example](README-create-git-handler.md#register-one-form-and-verify-its-result)
for a read-only command. In a generated group, put the registration in `src/Handler.ps1` inside the product
module. Load that file from the root `.psm1` before its export declaration and unregister the same handler
IDs on module removal. Follow the [module wiring example](README-create-git-handler.md#load-the-handler-from-a-standalone-module).
With the built Core imported in a fresh PowerShell session, import the new
product manifest by its path and verify the expected ID with `Get-QuietHandler -Binary <executable>`.
Call a supported read-only form and check its result before adding mutating forms.

Declare actual version/platform coverage. Preserve source, licence and resource provenance. Missing
or incompatible resources must fail explicitly or be prepared by their owning consumer under the
documented guard. Review [resource preparation](README-resources.md) when adding a resource or reader.

Document public commands, supported forms, unsupported variants, installation and examples in the
companion README. New scripts belong under `scripts/`; dependent libraries belong under
`scripts/lib/`, with mirrored documentation under `docs/scripts/` and `docs/scripts/lib/`.

## 4. Add independent tests

Follow [the Vagrant case walkthrough](README-add-companion-tests.md) to pair a case with its
fixture, catalogue metadata, focused launcher command and report.

Use the test companion for functional assertions, generated properties, malformed-input/fuzz corpora
and meaningful targeted mutations. Retain seeds, source identity, terminal summaries and failure
diagnostics. Mutating fixtures must be owned disposable repositories/directories.

Test observable effects independently of the returned projection. Distinguish native failures,
unsupported forms, missing tooling, skipped cases and incomplete runs. A metadata inventory is not
qualification, and running separate product suites does not establish cross-product integration.

## 5. CI

The generator registers the companion and generates its individual CI entry point from the catalogue. The shared
[companions-ci.yml](../.github/workflows/companions-ci.yml) entry calls
[ci.yml](../.github/workflows/ci.yml). [build/companions.yml](../build/companions.yml) declares companions,
image requirements and independent test suites.

The entry scripts delegate to [scripts/lib/CiCompanions.psm1](../scripts/lib/CiCompanions.psm1).
The library validates YAML, resolves dependencies and composes image plans. Existing image scripts
retain hash, architecture, identity and publication guards.

```mermaid
flowchart LR
    Y[build/companions.yml] --> L[scripts/lib/CiCompanions.psm1]
    L --> R[Independent test runners]
    L --> I[Ordered image layers]
    R --> W[Shared workflow]
    I --> W
```

### Register a companion

Merge the entry into the existing `companions` section; keep only one occurrence of each YAML
section. Vagrant is already registered:

```yaml
companions:
  Vagrant:
    requires: [Core]
    image: none
```

Here, `requires` determines dependency ordering for CI image composition. Keep it consistent with
the product's requirements. Shared dependencies are deduplicated and cycles are rejected. Core
remains the base; test requirements do not add reverse product dependencies to it.

Image participation is explicit:

- `base`: the Core foundation.
- `none`: no additional native-tool image layer.
- `overlay`: prepare the companion-owned, locked tool layer.

A companion that needs no native tool keeps `image: none` and ships no image contract. A companion
that ships one must declare `overlay`, so its layer is composed on top of its parent. The
`CompanionWorkflows` check enforces both directions through `Assert-QuietCiCompanionImages`:
- `CiCompanionOverlayContractMissing`: an overlay without `ci/Get-CiImageArguments.ps1`;
- `CiCompanionImageMustBeOverlay`: that contract on a `none` companion.

Test fixture Dockerfiles, such as Vagrant's `fixture/Dockerfile.vagrant`, are test data, not images.

Vagrant's current tests use fixtures without installing the Vagrant executable. `image: none`
describes that scope; it does not qualify real Vagrant execution.

### Register the functional suite

A suite names an existing test project and an exported runner. Vagrant's current declaration is:

```yaml
suites:
  Vagrant:
    test_project: Quietly.Vagrant.Tests
    command: Invoke-QuietVagrantTests
    requires: [Vagrant]
    core_evidence: false
```

The resolver adds Core transitively. Importing Core does not execute its entire test suite.
`core_evidence` requests the standard Core evidence campaign, not merely the Core dependency.

`All` automatically includes every declared suite. Launcher choices and runner selection use the
same catalogue. Tool dependencies do not implicitly enable another suite's mutation campaigns.

### Add a dedicated Core–Vagrant integration suite

Implement a separate test project with Core and Vagrant import dependencies and a runner that
actually exercises their interaction. Once its manifest and runner exist, a declaration can be:

```yaml
suites:
  CoreVagrantIntegration:
    test_project: Quietly.CoreVagrant.Integration.Tests
    command: Invoke-QuietCoreVagrantIntegrationTests
    requires: [Core, Vagrant]
    core_evidence: false
```

This is a **future registration example**. The delivered catalogue does not claim this integration
suite already exists. Missing projects and unexported commands are rejected. Follow the existing
runners' summary/progress contract consumed by
[Invoke-TestWorker.ps1](../scripts/Invoke-TestWorker.ps1).

The test requirement belongs to the integration suite. Core's product dependencies remain unchanged.
Two independently successful functional suites do not replace a joint integration test.

### Add a native-tool layer when needed

If future assertions need the real Vagrant executable, provide a native, verified layer and change
its participation to `image: overlay`. The
[module-specific CI container reference](README-module-specific-ci-container.md)
owns the file layout, contract fields, stage syntax, parent composition and fingerprint rules.
Follow that reference rather than duplicating image-building logic in a workflow.

Optional mutation controls belong to the suite's `qualification` section, with a RID, CLR major
version and variables implemented by its runner. YAML contains data and exported command identifiers,
not shell fragments. The shared workflow needs no companion-specific condition.

### Inspect and validate the selection

From the monorepo root:

```powershell
./scripts/Initialize-CiCompanions.ps1 -Suite Vagrant
./scripts/New-CiSuiteImage.ps1 -Suite Vagrant -RuntimeIdentifier linux-arm64 -PlanOnly
./scripts/New-CiSuiteImage.ps1 -Suite Vagrant -RuntimeIdentifier linux-x64 -WhatIf
./scripts/New-CiSuiteImage.ps1 -Suite Core,Git,Vagrant -RuntimeIdentifier linux-x64 -PlanOnly
```

The first command describes the selection. `PlanOnly` computes the final image without native
execution or registry access; its YAML reader may prepare the pinned parsing resource. Preparation
with `WhatIf` returns before effects. Several suites, as the develop warm-up job passes them, are
prepared one chain at a time: base first, then each overlay after its parent. Each layer is
prepared once.

Run the catalogue tests of the scripts:

```powershell
./scripts/Invoke-ScriptsTests.ps1 -Path 'unit/lib/CiCompanions.Tests.ps1','integration/lib/CiImagePlan.Tests.ps1','integration/entrypoints/CiCompanionPreviews.Tests.ps1','integration/workflows/CompanionsCi.Tests.ps1'
```

They read the catalogue and its malformed YAML, resolve suites and their image chains, check that a
parent fingerprint changes its children's identity, preview the preparation entry points and read the
shared workflows. They do not replace the new companion's tests or complete platform qualification.

To deliberately execute the current Vagrant fixture suite locally:

```powershell
./scripts/Invoke-WorkspaceCi.ps1 -Suite Vagrant -SkipBuild
```

An implemented integration suite is selected by its own name. Local reports use the ignored `.tmp/` root
printed by the monitored launcher.

### Understand triggers and qualification

`companions-ci.yml` plans changes across `src/**`, `build/**` and shared sources.
The same common entry sees owned product and test projects.
Its plan selects the changed suites, their dependency smokes and the `image_suites` whose Linux
images the develop `images` job warms first (see
[the selective CI contract](README-companion-layout-and-ci.md#linux-image-warm-up)).

The reusable/manual workflow also accepts a declared suite. Image preparation/publication retains
its existing restrictions. A catalogue entry, a local checkpoint and an unexecuted platform plan
are not qualification evidence.

The automatic entry uses the shared matrix. Any required-check names in branch
protection must match that entry; repository scripts do not modify remote branch protection.

Core's suite declares its pinned Git tool requirement because the Git companion's supported range
starts at 2.40. This is a test-tool requirement, not a reverse product dependency.

## 6. Refresh documentation and source contracts

Review the documentation affected by the actual change. Regenerate the relevant indexes:

```powershell
./scripts/Sync-ScriptsReadme.ps1 -Apply
./scripts/Sync-ScriptContracts.ps1 -Apply
./scripts/Sync-ResourcesReadme.ps1 -Apply
./scripts/Sync-DocsCredits.ps1 -Apply
./scripts/Invoke-WorkspaceChecks.ps1
```

A real workflow edit also requires reviewing its `docs/ci/github/` contract, updating its SHA-256
receipt and running `Sync-GitHubWorkflowsReadme.ps1 -Apply`. Registering another companion or suite
in the catalogue supplies a product profile to the existing shared CI planner.

Internal projects are discovered from their Git-tracked manifests; no workspace source lock is
generated. Change dedicated external dependency locks only when their reviewed inputs change.
See [source identity](README-source-identity.md).

Run the required qualification for the delivered revision before claiming release readiness.
A commit does not authorize pushing, and a push does not authorize publication.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
