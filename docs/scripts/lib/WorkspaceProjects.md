# WorkspaceProjects.psm1

<!-- script-source:begin -->
Source file: [`lib/WorkspaceProjects.psm1`](../../../scripts/lib/WorkspaceProjects.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/WorkspaceProjects.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Get-QuietWorkspaceProjects','Get-QuietWorkspaceBuildProjects','Get-QuietWorkspaceDotNetHost','Get-QuietWorkspaceBuildSelection','Get-QuietWorkspaceTestSuites','Get-QuietWorkspacePackages','Get-QuietWorkspaceSuiteNames','New-QuietWorkspaceSuiteParameter','New-QuietWorkspaceLauncherParameter','Get-QuietWorkspaceSuiteSelection','Get-QuietWorkspaceCompanionCompletion'
```


Get-QuietWorkspaceDotNetHost only reads an existing private SDK receipt for the global.json version, matching the native RID and the stable framework declared by the fixture BuildProjects entry. Test workers use that host without installation or profile changes. Each owning test manifest's TestCatalogue.Runner takes precedence over naming conventions; the YAML must agree.

## Qualification coverage

When the CI catalogue exists, every discovered business module must declare its owning suite, test module and runner there. Undeclared newly generated companions fail before suite execution; All cannot silently omit them. Dedicated integration-only test projects remain supported.

## Scoped CI execution

Get-QuietWorkspaceBuildSelection resolves inert test manifests and transitive RequiredModules, rejecting missing local dependencies. Core selects only Core/Core.Tests. The Module parameter set resolves exact package roots and their dependencies through that same closure; Core packaging never requires Git outputs. All and public package campaigns retain the complete build; RunProfiles selects Core helpers only.

When build/companions.yaml exists, suite names and runner selection come from its independent
suite declarations through lib/CiCompanions.psm1. Integration suites can name a dedicated exported
runner and require multiple products without reverse product dependencies. Manifest discovery
remains available for package/build inventory and fixtures without the YAML.

## Purpose

The foundational project-discovery library for the entire `scripts/` orchestration layer: it answers
"what modules exist in this monorepo, in what dependency order, which are test companions of which
business module, and which are allowed to be published" purely by reading each project directory's
`.psd1` manifest as inert data — explicitly *never* importing any module code during discovery (the
fixture comment in its own test, "Creates an inert manifest and a module that would fail if discovery
imported it," underscores how deliberate this is). This is the business problem of a multi-package
monorepo needing a safe, side-effect-free way to enumerate the `Quietly` and `Quietly.*` project
directories, build their dependency DAG, and classify publishability — without ever executing
untrusted or not-yet-built module code just to find out what exists. It is imported, directly or
transitively via `Common.psm1`, by nearly every script in this folder that needs the project catalogue:
confirmed direct imported sites include `lib/Sync-Credits.psm1:43`, `lib/Test-WorkspacePackage.psm1:76`,
`lib/SourceIdentity.psm1:9` (making it transitively available through `Common.psm1` to everything that loads
that), and it is the subject of a dedicated, substantial Pester test file,
`test/scripts/unit/lib/WorkspaceProjects.Tests.ps1`.

## Usage

This is a pure function library with no top-level `param()` — it is loaded via imported:

```powershell
Import-Module (Join-Path $PSScriptRoot 'WorkspaceProjects.psm1') -DisableNameChecking -ErrorAction Stop
```

Exported functions:

- `Get-QuietWorkspaceBuildProjects -WorkspaceRoot <string>` — returns declared portable `Package`, `Project`, `TargetFramework` and `Output` rows from `PrivateData.Quietly.BuildProjects`. The shared solution build and binary identity consume this same function. Missing declarations mean a pure PowerShell package with no compiled outputs. Invalid paths, frameworks absent from the project XML, duplicate/overlapping outputs, links and DTDs fail. See [compiled distributions](../../README-workspace-projects.md#compiled-distributions) for a new-consumer example and the RAC-BUILD-001 contract.
- `Get-QuietWorkspaceProjects -WorkspaceRoot <string> (mandatory)` — discovers, order-validates
  (topological sort by `RequiredModules`), and returns every `Quietly` or `Quietly.*` project
  directory under `WorkspaceRoot` as a `[pscustomobject]` with `Name`, `IsTest`, `Suite`,
  `TestsModule`, `TestCommand`, `RequiredModules`, `Dependencies`, `Manifest`.
- `Get-QuietWorkspaceTestSuites -WorkspaceRoot <string> (mandatory)` — resolves each business module
  to its declared test companion and exported runner command name.
- `Get-QuietWorkspacePackages [-WorkspaceRoot <string>] [-Publishable] [-NonPublishable]` —
  `WorkspaceRoot` optional (defaults to the script's own parent directory); `Publishable`/
  `NonPublishable` switches are mutually exclusive (throws `WorkspacePackageFiltersAreExclusive` if
  both given).
- `Get-QuietWorkspaceSuiteNames -WorkspaceRoot <string> (mandatory) [-Scope <'Host'|'Container'>='Host']`.
- `New-QuietWorkspaceSuiteParameter -WorkspaceRoot <string> (mandatory) [-Scope <'Host'|'Container'>='Host']`
  — builds a dynamic `Suite` parameter with native `ValidateSet` tab-completion for a calling launcher
  script.
- `New-QuietWorkspaceLauncherParameter -WorkspaceRoot <string> (mandatory) -BoundParameter <IDictionary> (mandatory) [-Scope <'Host'|'Container'>='Host']`
  — the whole `dynamicparam` block of a launcher: the same parameter, for the `WorkspaceRoot` found in the
  launcher's `$PSBoundParameters`, or else for the default. An empty `WorkspaceRoot` is refused.
- `Get-QuietWorkspaceCompanionCompletion -WorkspaceRoot <string> (mandatory) -Argument <IDictionary> (mandatory)`
  — the companion suites other than Core that match the typed word: the Tab completion of
  `Invoke-Quiet.ps1 -Companion`. `-Argument` is the `$PSBoundParameters` of the completer block.
- `Get-QuietWorkspaceSuiteSelection -WorkspaceRoot <string> (mandatory) [-Suite <string>='All']`.

Example:

```powershell
Import-Module (Join-Path $PSScriptRoot 'WorkspaceProjects.psm1') -DisableNameChecking -ErrorAction Stop
$projects = Get-QuietWorkspaceProjects -WorkspaceRoot 'C:\code\...\Quietly'
```

## Dependencies

- No imported files and no external process — entirely self-contained PowerShell using only
  `Get-ChildItem`, `Import-PowerShellDataFile`, and `[IO.File]::ReadAllTextAsync`.
- Filesystem assumption: every discovered project directory must contain a `.psd1` manifest named
  exactly `<DirectoryName>.psd1` (line 36-37) in strict UTF-8 (line 40): a byte that is not UTF-8 is refused,
  with or without a byte order mark; a reparse-point (symlinked) project directory or manifest file is explicitly
  rejected (lines 34, 38).

## Side effects

- None — this is a pure, read-only discovery library. It never writes a file, never imports a module,
  never shells out. The strongest guarantee it makes (and the one its own test fixture is specifically
  designed to verify) is that discovery cannot accidentally execute a project's module code.

## Findings

- No bugs found in the topological sort (`Get-QuietWorkspaceProjects`, lines 63-71): it correctly
  detects and throws `WorkspaceProjectDependencyCycle` when no progress can be made in a full pass,
  rather than looping forever or silently returning a partial/incorrectly-ordered list.
- DESIGN: `Get-QuietWorkspaceProjects` infers whether a project is a test companion purely from a
  naming convention, the `.Tests` suffix read by `ConvertFrom-QuietModuleName`, rather than from any
  explicit manifest declaration. This is a reasonable, simple convention, but it means renaming a
  project in a way that happens to end in `.Tests` (or not) silently changes its classification
  with no manifest-level override available; a module that is a test companion but doesn't follow the
  naming convention (or vice versa) would be misclassified with no way to correct it short of
  renaming the directory.
- Fixed finding: the project name used to be sliced in place, with the prefix and the suffix of the
  former `FrenchExDev2.QuietCli.<Group>.PoSh` convention repeated as independent literals. The
  convention now lives in one place, [WorkspaceLayout](WorkspaceLayout.md): `Get-QuietModuleName`
  builds a name (`Quietly` for Core, `Quietly.<Group>` for a companion, `.Tests` for a test
  companion) and `ConvertFrom-QuietModuleName` reads one back. Discovery, `Suite` and the
  dependency walk all go through them, in the exact case of the name.
- No issue found with `Get-QuietWorkspacePackages`'s publishability classification (lines 232-246): the
  explicit `Publishable` boolean-type check (line 238: throws `WorkspacePublishableMustBeBoolean` if
  present but not a bool) and the mutually-exclusive filter switches are both correctly guarded, and
  the package-name format is validated by regex (line 242) before being trusted downstream.
- CONVENTION: this file does use the async-read pattern for manifest-encoding validation
  (`ReadAllTextAsync(...).GetAwaiter().GetResult()`, line 40), consistent with AGENTS.md — one of the
  few scripts in this batch that is fully compliant with that specific rule throughout its body.
- Fixed finding: the encoding check used `[Text.UTF8Encoding]::new($false,$true)`, which accepts an invalid
  byte after a byte order mark: the reader then switches to its own lenient UTF-8. The decoder of line 40
  starts with that mark itself, so the reader keeps it and refuses the byte.
- Testability: `test/scripts/unit/lib/WorkspaceProjects.Tests.ps1` writes synthetic manifests whose
  module would throw if imported, proving discovery never executes module code. It covers directories
  outside a group, empty, truncated and executable manifests, invalid UTF-8, and each refused build
  declaration. The library is a PSMutant target of `test/scripts/psmutant.config.json`. The mutants that
  change nothing are declared with their proof, above their line or under `equivalents` in that file.
- No security concern: all inputs are local, trusted repository manifests; the explicit
  reparse-point/symlink rejection (lines 34, 38) is itself a thoughtful defensive measure against a
  manifest directory being swapped out via a symlink between discovery passes.

## Verdict

This is the best-designed and best-tested script in the entire review batch — no bug, no missing test
coverage, and it is the one file that actually gets the property/fuzz/mutation testing strategy
AGENTS.md mandates. The improvement it called for is done: the naming convention is defined once,
in [WorkspaceLayout](WorkspaceLayout.md).

## .NET tooling review

Get-QuietWorkspaceSuiteNames exposes DotNet as a host-only focused automation suite. It is not a new business module or Gallery package and is not silently added to Core/All release qualification. Source suite-name validation continues to reject a companion manifest colliding with a reserved focused suite name.

<!-- script-contract:begin -->
## Execution contract

Purpose: Discovers inert module manifests and orders local projects by their declared dependencies.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

Read-only property projections use script blocks so metadata remains available during WhatIf; mutating operations retain their existing operation guards.

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/lib/WorkspaceProjects.psm1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
