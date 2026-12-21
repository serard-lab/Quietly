# Test-SdkReadiness.psm1

<!-- script-source:begin -->
Source file: [`lib/Test-SdkReadiness.psm1`](../../../scripts/lib/Test-SdkReadiness.psm1)
<!-- script-source:end -->

Implements [Test-SdkReadiness.ps1](../Test-SdkReadiness.md). Exports only "Invoke-QuietScriptTestSdkReadiness". Imported without name checking; import defines the command without running the operation.

# Test-SdkReadiness.ps1

## Purpose

Answers, without installing, building, or publishing anything, whether this machine's .NET SDK
matches the pinned `global.json` version and whether ReadyToRun (Crossgen2) publication is actually
feasible for every RID that `Build-Workspace.ps1 -ReadyToRun` would target. This solves a recurring
pain point in AOT/ReadyToRun workflows: `dotnet publish -p:PublishReadyToRun=true` can fail late and
confusingly if the matching `Microsoft.NETCore.App.Crossgen2.<Rid>` package isn't published for the
locally installed runtime version, or if the installed SDK has silently drifted from the pin. Running
this first turns that failure into an actionable, itemized report. It is referenced directly from
[README-agents-sdk-readiness.md](../../README-agents-sdk-readiness.md) and cross-referenced by name
inside its own `-Update` gap-remediation output (`scripts/lib/Test-SdkReadiness.psm1:156`: "recheck
with ./scripts/Test-SdkReadiness.ps1 after updating"), i.e. it is meant to be re-run after any attempt
to close a reported gap. It is a diagnostic entry point, not something other
scripts call programmatically — no other `scripts/*.ps1` file in this folder invokes it.

## Usage

```
[CmdletBinding()]param(
    [string]$WorkspaceRoot=(Split-Path $PSScriptRoot -Parent),
    [ValidateSet('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')][string[]]$RuntimeIdentifier=@('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64'),

    [switch]$Offline,
    [switch]$Update
)
```

- `WorkspaceRoot` (string, optional) — QuietCli2 workspace containing `global.json` and
  `runtime-targets.json`. Defaults to the script's parent directory.
- `RuntimeIdentifier` (string array, optional, validated against 6 known RIDs) — RIDs to check for the
  net11.0 `lib/engine/<rid>` publications. Defaults to all 6.

- `Offline` (switch, optional) — skips every network call and reports those fields as `Unknown`
  instead of failing.
- `Update` (switch, optional) — performs no install/publish; additionally prints the exact remediation
  command for each detected gap.

Example:

```powershell
./scripts/Test-SdkReadiness.ps1 -Update
./scripts/Test-SdkReadiness.ps1 -Offline -RuntimeIdentifier linux-x64
```

## Dependencies

- Imports `Common.psm1` (`scripts/lib/Test-SdkReadiness.psm1:211`), which transitively loads
  `ReportPaths.psm1`, `Ci.Process.psm1`, `SourceIdentity.psm1`, `RuntimeTargets.psm1` — though this
  module itself only actually uses `Invoke-CiProcess` (via its own `Invoke-QuietDotnetQuery` wrapper,
  `scripts/lib/Test-SdkReadiness.psm1:31`).
- Shells out to `dotnet --list-sdks`, `dotnet --list-runtimes`, `dotnet --version` via
  `Invoke-CiProcess` (never through `quiet`, consistent with the Ci.Process.psm1 contract of running CI
  tools "independently of the product engine").
- Network calls (skipped entirely under `-Offline`): `Invoke-RestMethod` against
  `dotnetcli.blob.core.windows.net/dotnet/release-metadata/releases-index.json` (`scripts/lib/Test-SdkReadiness.psm1:78`) and
  `api.nuget.org/v3-flatcontainer/microsoft.netcore.app.crossgen2.<rid>/index.json` (`scripts/lib/Test-SdkReadiness.psm1:94`), each
  with a 15-second timeout.
- Filesystem assumption: `global.json` must exist at `WorkspaceRoot` (explicit throw at `scripts/lib/Test-SdkReadiness.psm1:12` if
  missing).

## Side effects

- None that persist: this script only reads `global.json`, queries `dotnet` read-only subcommands, and
  (unless `-Offline`) makes two kinds of read-only HTTPS GET requests. It writes nothing to disk and
  never calls `dotnet install`, `dotnet publish`, or any mutating command — this is explicitly called
  out twice in the doc comment ("This never installs an SDK or calls dotnet publish").
- Writes to the console: in interactive sessions (or always under `-Update`), renders a UTF-8
  box-drawing summary table (`Write-QuietReadinessTable`, `scripts/lib/Test-SdkReadiness.psm1:111-139`) and, under `-Update`, a list
  of suggested remediation commands (`Write-QuietReadinessProposals`, `scripts/lib/Test-SdkReadiness.psm1:140-164`) — but these are
  pure `Write-Host` calls with no retry or installation performed.
- Returns a `[pscustomobject]` (SchemaVersion 1) to the pipeline unconditionally (`scripts/lib/Test-SdkReadiness.psm1:261`), intended
  for callers to branch on without re-parsing text (per the `.OUTPUTS` doc comment).

## Findings

- No bugs found in the core comparison logic: pinned-vs-installed (`scripts/lib/Test-SdkReadiness.psm1:223`),
  pinned-vs-effective (`:223`), pinned-vs-channel (`:224`), and per-RID Crossgen2 availability
  (`scripts/lib/Test-SdkReadiness.psm1:227-236`) are all
  simple, correctly-scoped string/version comparisons with explicit `Unknown`/`RuntimeNotInstalled`/
  `Published`/`NotPublished` status states.
- DESIGN: `Write-QuietReadinessTable`'s box-drawing table (`scripts/lib/Test-SdkReadiness.psm1:119-132`)
  is a fixed-width table (hardcoded `78`, `18`, `24`, `21` column widths) that does not adapt to the
  actual terminal width. This script's table is a one-shot diagnostic printout rather than a persistent
  monitor, so the "redraw on resize" rule for monitors does not apply, but a one-shot table could still
  compute its layout from the current width at display time — this script does not do that; it always
  prints an 80-column summary box and an 86-column RID table regardless of actual console width, which
  can wrap awkwardly in a narrow terminal.
- No `Duration` column applies here — this is not a timed run, so that specific AGENTS.md rule does not
  apply to this script.
- Fixed findings:
  - **Testability.** Every helper was declared inside the exported function, so tests could not replace them, and the console decision read `[Environment]::UserInteractive` directly. The helpers are now private module functions, and the decision is the private `Test-QuietReadinessInteractive`.
  - **Summary box.** Its rows were one column narrower than the 80-column border.
  - **Status column.** It was 14 characters wide, so `RuntimeNotInstalled` (19 characters) pushed the right border out. The column is now 19 wide.
  - **`#requires`.** It stood inside the function body; it now heads the module.
  - **Dead branches.** `Get-QuietLocalRuntimeVersion` parses runtime versions with `[version]::TryParse` instead of a `try`/`catch` whose `null` was filtered out anyway, and returns the highest match directly; an offline row no longer builds a placeholder Crossgen2 result that was never read. A failed `Invoke-QuietDotnetQuery` emits no line instead of returning an empty array that every caller already flattened through the pipeline.
  - **Unverified feasibility.** `ReadyToRunFeasible` was `true` when every row was `Unknown` (under `-Offline`, or when NuGet was unreachable), reporting a ReadyToRun build as possible without any evidence. It is now `true` only when every row is `Published`, and each `Unknown` row adds a `Crossgen2Unverified: <framework>/<rid> (offline|nuget.org unreachable)` gap with its own proposal: rerun online. The contract in [README-agents-sdk-readiness.md](../../README-agents-sdk-readiness.md) records the change.
  - **Console language.** The table, gaps and proposals were printed in French; they are now in English, like every other repository script.
- Tests: [`unit/lib/Test-SdkReadiness.Tests.ps1`](../../../test/scripts/unit/lib/Test-SdkReadiness.Tests.ps1) replaces `dotnet` (`Invoke-CiProcess`), the two HTTPS indexes (`Invoke-RestMethod`) and the console with doubles. It covers:
  - the exact queries, URIs and timeouts, and the full report shape;
  - each gap and its order, and numeric runtime selection;
  - offline, unreachable and missing-channel results (each unverified row a gap, feasibility false), and failed dotnet queries;
  - the defaults and validation, and WhatIf;
  - exact table rendering, with every box line at its border width;
  - one proposal per gap kind, including the online recheck of an unverified target;
  - each helper directly: the dotnet query filter and its failure, runtime selection for platform frameworks, found/absent/unreachable channels, an unreachable Crossgen2 index and exact runtime matching;
  - the ShouldProcess action text and the helper import path.

  The `SdkReadiness` mutation target (Break 100) mutates every function of the module.
- No security concern: only read-only network calls to well-known, hardcoded first-party endpoints
  (official .NET release index, NuGet flat container API); no secrets, no write access.

## Verdict

Fit for purpose as a pre-flight diagnostic and genuinely useful for its "don't find out about a
Crossgen2 gap mid-publish" goal. Its helpers are unit-tested and mutation-tested without `dotnet` or network access, and it only claims ReadyToRun feasibility when every target was positively verified.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads the pinned SDK version and rollForward policy straight from global.json.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
