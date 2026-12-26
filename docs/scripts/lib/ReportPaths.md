# ReportPaths.psm1

<!-- script-source:begin -->
Source file: [`lib/ReportPaths.psm1`](../../../scripts/lib/ReportPaths.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/ReportPaths.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/ReportPaths.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Get-QuietReportRoot'
```


## Purpose

Provides one shared function, `Get-QuietReportRoot`, that returns the directory of a report category (such as `workstation`, `coldstart` or `runtime-diagnosis`) inside the workspace: `.tmp/<category>` locally, which Git ignores, and `artifacts/<category>` in CI, where the upload steps expect it. Reports never go to the system temporary directory ([AGENTS.md](../../../AGENTS.md) rule 11). `Common.psm1` re-exports it.

## Usage

`Get-QuietReportRoot` parameters:

| Parameter | Type | Mandatory | Default |
|---|---|---|---|
| `WorkspaceRoot` | `string` | Yes | — |
| `Category` | `string` (`ValidatePattern('^[a-z][a-z0-9-]*$')`) | Yes | — |
| `ContinuousIntegration` | `bool` | No | `($env:CI -ceq 'true' -or $env:GITHUB_ACTIONS -ceq 'true')` |

This file is not an executable script itself (no top-level `param()`/`[CmdletBinding()]`); it only defines a function, so it is always imported, never invoked directly.

```powershell
Import-Module (Join-Path $PSScriptRoot 'ReportPaths.psm1') -DisableNameChecking -ErrorAction Stop
$root = Get-QuietReportRoot -WorkspaceRoot $WorkspaceRoot -Category 'coldstart'
```

## Dependencies

- None — no `Import-Module`, no imported of other files, no external process calls. Pure, self-contained logic using only `[IO.Path]`, `[Security.Cryptography.SHA256]`, and `[Text.Encoding]`.
- Reads two environment variables, `$env:CI` and `$env:GITHUB_ACTIONS` (line 14), to auto-detect a CI context when `-ContinuousIntegration` is not explicitly passed.

## Side effects

- None. This function is purely computational — it only returns a path string; it never creates, deletes, or writes anything to disk itself. Callers are responsible for creating the directory it names.

## Findings

- No defects found; the function does exactly one well-bounded thing and does it carefully.
- DESIGN: a checkout keeps its reports, so two checkouts never share a directory. A script that walks the workspace without Git's ignore list must skip `.tmp`.
- DESIGN: the CI-path (`Join-Path $workspace ('artifacts/'+$Category)`, line 16) hardcodes the `artifacts/` segment inline rather than sourcing it from a shared constant. Since this convention ("CI artifacts live under `artifacts/<category>`") recurs across other scripts and the CI workflow YAMLs in this ecosystem (e.g. `Show-ColdStartMatrixReport.ps1`'s default `-ArtifactsDirectory`), a future rename here would silently diverge from those other hardcoded occurrences instead of failing fast. This is a DRY concern shared with several other scripts, not unique to this file, but `ReportPaths.psm1` is the natural single place to anchor it since everything else is meant to flow through it.
- No input-validation gap: `-Category` is restricted by a strict `ValidatePattern` (line 14) to lowercase-alphanumeric-hyphen strings, explicitly preventing path-traversal or absolute-path injection through that parameter. `-WorkspaceRoot` is not similarly pattern-validated, but it is passed through `[IO.Path]::GetFullPath` (line 15), which normalizes it; a caller-supplied `WorkspaceRoot` pointing somewhere unintended is a caller error, not a vulnerability in this function, since the function only derives a path string and never acts on it.
- Tests: [`unit/lib/ReportPaths.Tests.ps1`](../../../test/scripts/unit/lib/ReportPaths.Tests.ps1) covers the CI and local paths, workspace isolation, the CI environment defaults, a seeded property over 200 generated Unicode workspaces (local root under `.tmp`, distinct from CI, trailing separator ignored, sibling workspace and category separated) and generated path-like categories rejected in both modes. [`integration/HeadlessMonitorContract.Tests.ps1`](../../../test/scripts/integration/HeadlessMonitorContract.Tests.ps1) checks that the four local launchers open their visible monitor and print its reopening command only under `-not $Headless`. Both moved from the Tooling companion, which ran them from `Core.Tests/ReportPaths.Tests.ps1`.

## Verdict

Fit for purpose as-is; this is a small, correct, well-isolated utility with its own dedicated test file. No functional rework is needed — the only improvement worth considering is centralizing the hardcoded `artifacts/` segment (line 16) so it cannot silently drift from the same literal used elsewhere.

## Dependency and regression contract

Path components are passed separately to System.IO.Path.Combine. Returned paths use native separators and remain stable across trailing-separator variants.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the workspace directory of one report category: .tmp locally, artifacts in CI for its upload contracts.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
