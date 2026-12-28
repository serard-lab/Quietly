# Build-Workspace.ps1

<!-- script-source:begin -->
Source file: [`Build-Workspace.ps1`](../../scripts/Build-Workspace.ps1)
<!-- script-source:end -->

## Scoped CI execution

Suite selects the test module and transitive RequiredModules closure. A scoped owned solution contains its projects; undeclared ProjectReferences fail before compilation. All preserves the complete solution. Incremental compilation reuses valid MSBuild outputs; portable publications remain --no-build. Matrix calls publish only their tested RuntimeIdentifier; packaging retains every required RID. WhatIf creates no scoped solution.

`ReuseVerifiedBuild` always restores that complete selected solution before returning verified
cached distributions or narrowing compilation to stale/unpublished projects. Binary cache archives
do not contain `obj/project.assets.json`; downstream offline container staging needs those assets
to find the restored dependency closure. A cache hit therefore skips compilation and publication,
while restore still runs with vulnerability auditing enabled. It never restores unselected companions.
The layout regression covers an empty intermediate tree, complete reuse, documentation-only
compilation beside cached products, restore failure and an omitted-restore mutant.

`RequireVerifiedBuild` verifies the downloaded build and restores the selected NuGet graph without compiling or publishing. A missing or incompatible distribution fails the step. A shipped portable build whose manifest does not name every requested ReadyToRun slot is stale, so `ReuseVerifiedBuild` republishes it. `ReadyToRunBaselineDirectory` additionally publishes IL versions of the selected ReadyToRun apphost slots for paired benchmarking. This keeps the portable solution build to one invocation.

## Purpose and usage

Compiles `Quietly.slnx` once in Release by default, then prepares the portable distributions declared by the discovered packages, without tests or registry publication. Both local launchers and GitHub workflows use this same entry point.

```powershell
# Rebuild every C# project in Quietly.slnx, without preparing distributions.
./scripts/Build-Workspace.ps1 -SolutionOnly
# Local build: ReadyToRun by default, for every RID this host can precompile (all six on Windows x64).
./scripts/Build-Workspace.ps1 -Configuration Release
# IL only: no precompiled engine and no library slot.
./scripts/Build-Workspace.ps1 -Configuration Release -NoReadyToRun
# GitHub matrix row: precompile the RID actually tested.
./scripts/Build-Workspace.ps1 -Suite Core -Configuration Release -RuntimeIdentifier linux-musl-arm64 -ReadyToRun -ReadyToRunRuntimeIdentifier linux-musl-arm64
# Windows x64 packaging runner: precompile every release RID.
. ./scripts/lib/RuntimeTargets.psm1
./scripts/Build-Workspace.ps1 -Configuration Release -ReadyToRun -ReadyToRunRuntimeIdentifier @((Get-QuietRuntimeTargets $PWD.Path).Rid)
```

`WorkspaceRoot` defaults to the repository root; `Configuration` accepts Release/Debug. `RuntimeIdentifier` selects embedded net11.0 distributions (all six by default). ReadyToRun is the default. `ReadyToRunRuntimeIdentifier` defaults to the published RIDs that this host's Crossgen2 can compile, from the [documented table](https://learn.microsoft.com/en-us/dotnet/core/deploying/ready-to-run#cross-platformarchitecture-restrictions) that `Get-QuietReadyToRunTargets` encodes: all six on Windows x64, the four Linux RIDs on a Linux host, the host RID alone on a host the table does not list, such as Windows Arm64. The other RIDs stay IL. `-ReadyToRun` states the default explicitly. `-NoReadyToRun` publishes IL only; combined with `-ReadyToRun` or with targets, it fails with `ReadyToRunSwitchConflict` before compilation. A precompiled target must also be in `RuntimeIdentifier`.

Each precompiled RID gets a Crossgen2 engine at `lib/engine/<rid>`, and every shipped library distribution, such as the Git parser, a precompiled slot at `<output>/<rid>` (`lib/parser/net11.0/<rid>`). A test runner, such as `lib/parser-tests`, is never precompiled.

`SolutionOnly` builds the selected solution and its declared target frameworks with incremental MSBuild reuse. The solution groups the three production packages under `src` and all `*.Tests` companions under `test`; pure PowerShell packages appear as solution files. Repository-wide `Directory.Build.props` enables `TreatWarningsAsErrors=true` for direct project builds and solution builds alike. This mode requires no PTY publication receipts, does not update `lib/` distributions or their manifests, and rejects runtime-publication options, `-ReadyToRun` and `-NoReadyToRun` included. Standard `-WhatIf` returns before any build, restore or filesystem effect.

## Outputs and dependencies

All distributions are prepared through [WorkspacePublication](lib/WorkspacePublication.md)
in a fresh staging directory before replacing their files by rename. This also permits
rebuilding while an existing PowerShell session uses a published assembly on Windows.
That session keeps its previous assembly until restarted. Locked previous files are
retained under `.quiet-previous-<id>` with a warning, rather than blocking dotnet's copy
step. Failed publication leaves existing files intact; promotion errors restore replaced
files. Concurrent builds/imports into the same output remain unsupported.

Requires the pinned SDK/runtime packs, Common.ps1, valid PTY receipts and NuGet restore availability. Commands use Ci.Process.ps1. The portable net11.0 output remains at `lib/engine`. ReadyToRun net11.0 outputs live at `lib/engine/<rid>`; the other RID distributions stay IL. No net10.0 engine is built. A shipped library keeps its portable IL build at its declared output and gets one precompiled `<output>/<rid>` slot per ReadyToRun RID; its slots are class libraries, so their check covers the managed machine and no apphost. Portable manifests list only this build's selected slots, so stale directories cannot silently override a later portable build. Existing generated directories are retained; no source, profile or registry is changed.

Every manifest binds source and binary hashes. ReadyToRun receipts require the CLR native header and RTR signature of the assembly the project declares (`AssemblyName`, else the project file name); Linux architecture checks account for the native OS override in the PE machine field. Protocol.ps1 selects an engine slot, and the Git module's Managed.ps1 a parser slot, for the actual CLR and RID, otherwise portable IL.

`Get-QuietWorkspaceBuildProjects` supplies `Package`, `Project`, `TargetFramework` and `Output` from each manifest's inert `PrivateData.Quietly.BuildProjects` declaration. Before compilation, the script checks that every declared project belongs to the solution and snapshots its compiler inputs. The solution builds every target framework, including tooling projects that have no packaged output. Each declared portable output is then prepared with `dotnet publish --no-build` (which also disables restore), and its integrity receipt is written only after success. No common solution `-o` directory mixes project outputs. A failed solution build prevents all distribution preparation.

RID/ReadyToRun engine and library-slot publications remain separate compilations because their architecture and Crossgen2 settings differ from portable builds. They are the only remaining compilations by project in the shared build. Adding a compiled consumer requires adding its project to the solution and declaring its outputs; neither this script nor the local/GitHub launchers needs another project list. See [the catalogue contract](../README-workspace-projects.md#compiled-distributions).

## Critical review

- The build rejects targets outside the published set. The two target frameworks are deliberately separate outputs; a Windows R2R assembly is never placed in the universal portable slot.
- Targeted publications record verified ReadyToRun output. Header presence establishes format, not complete AOT execution or a performance improvement.
- `test/scripts/integration/entrypoints/Build-Workspace.Tests.ps1` runs a copy of the script with stubbed libraries: one solution build per invocation, one no-build portable publication per declared distribution, one precompiled engine and one library slot per selected RID and none for a test runner, the host-limited default, the IL baseline, no-effect preview, SolutionOnly, fail-fast behavior and each refused option combination. The Core case `ReadyToRun routes each RID and CLR to its precompiled slot or the portable fallback` covers the 64 target subsets of the module's routing, malformed manifests and the portable fallback of the built Core. `test/scripts/unit/lib/WorkspaceProjects.Tests.ps1` verifies build declarations. Actual twelve-publication compilation and a Linux Docker import are separate integration evidence.
- Crossgen2 host support matters: Linux matrix jobs precompile their Linux RID; the Windows x64 packaging runner builds all six. The default follows the official [.NET R2R restrictions](https://learn.microsoft.com/en-us/dotnet/core/deploying/ready-to-run#cross-platformarchitecture-restrictions) and assumes no cross-OS compilation the table does not list. A Linux host compiling the musl RIDs from glibc, or the reverse, relies on the table's undivided "Linux" entry.

## Verdict

ReadyToRun is the default of every build, local ones included, and GitHub qualification and packaging still enable it explicitly. The manual A/B workflow and `Invoke-ColdStartMatrix.ps1` measure that default build as their baseline and keep a separate IL candidate ([New-IlCandidate](New-IlCandidate.md)); their timings do not gate develop delivery.



<!-- script-contract:begin -->
## Execution contract

Purpose: Builds the solution and prepares declared distributions; does not run tests or publish packages.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/Build-Workspace.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
