# AgentDocuments.psm1

<!-- script-source:begin -->
Source file: [`lib/AgentDocuments.psm1`](../../../scripts/lib/AgentDocuments.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/AgentDocuments.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/AgentDocuments.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Copy-QuietProductionAgentDocuments','New-QuietSkillDocumentText'
```


## Purpose

Supplies two helper functions used to produce the agent-facing documentation bundle (`AGENTS.md`, `SKILL.md`, `openai.yaml`) that ships inside the public Core package and that backs the Claude Code skill document. It solves the problem of keeping that bundle byte-identical, UTF-8/LF-only, and non-empty whenever it is copied into a staging or distribution directory. It is invoked by `scripts/New-WorkspacePackage.ps1` (line 49, when packaging `Quietly`) and by `scripts/Sync-SkillDocument.ps1` (line 21, when regenerating `docs/agents/SKILL.md` from `docs/agents/AGENTS.md`).

## Usage

This file defines a function library; it has no script-level `param()` block and must be imported before use.

| Function | Parameter | Type | Mandatory | Default |
|---|---|---|---|---|
| `Copy-QuietProductionAgentDocuments` | `WorkspaceRoot` | `string` | No (no `Mandatory` attribute, no validation) | none |
| `Copy-QuietProductionAgentDocuments` | `ModuleDirectory` | `string` | No (no `Mandatory` attribute, no validation) | none |
| `New-QuietSkillDocumentText` | `AgentsText` | `string` | Yes | none |

```powershell
. ./scripts/AgentDocuments.psm1
Copy-QuietProductionAgentDocuments -WorkspaceRoot (Split-Path $PSScriptRoot -Parent) -ModuleDirectory $stage
```

## Dependencies

- No imported of other scripts.
- Uses only `System.IO.File` async APIs (`ReadAllBytesAsync`, `WriteAllBytesAsync`) and `System.IO.Directory.CreateDirectory`.
- Assumes `docs/agents/AGENTS.md`, `docs/agents/SKILL.md`, and `docs/agents/openai.yaml` exist under `WorkspaceRoot` and are already UTF-8/LF.

## Side effects

- Reads the three fixed-name documents under `<WorkspaceRoot>/docs/agents` (line 12-19).
- Creates `<ModuleDirectory>/resources/agents` (line 20).
- Writes the three documents' bytes unmodified into that directory (line 21).

## Findings

- DESIGN: line 11's `param([string]$WorkspaceRoot,[string]$ModuleDirectory)` has no `[Parameter(Mandatory)]` and no path validation on either parameter. An empty or `$null` value flows straight into `[IO.Path]::Combine` (lines 12–13) and fails with a generic PowerShell error rather than a clear, named one — unlike the throw-with-named-sentinel pattern used two lines later (line 17, `'AgentDocumentMustBeNonemptyUtf8Lf'`).
- The validation throw at line 17 (`throw 'AgentDocumentMustBeNonemptyUtf8Lf'`) does not say *which* of the three documents (`AGENTS.md`, `SKILL.md`, `openai.yaml`) failed the empty/CR check, which makes triage harder than necessary when one of the three is accidentally edited with CRLF line endings.
- Good: both functions correctly use `.GetAwaiter().GetResult()` over async file APIs (lines 15, 21) rather than their synchronous equivalents, in line with the repository's async-preference convention.
- The list of expected filenames (`'AGENTS.md','SKILL.md','openai.yaml'`, line 14) is a hardcoded literal array rather than a shared constant; reasonable for a narrow, stable contract, but it means adding a fourth agent document requires editing this file directly with no compiler-checked single source of truth.
- Testability: exercised by `Quietly.Tests/AgentInstructions.Tests.ps1` (imports this file at line 90 and calls `Copy-QuietProductionAgentDocuments` at line 161), so the happy path has real coverage. No test was found specifically targeting the CRLF/empty-content rejection path (line 17) in isolation.

## Verdict

Fit for purpose: small, correctly uses async I/O, and has a real Pester caller. The single highest-priority fix is adding `[Parameter(Mandatory)]` plus basic validation to both public functions' parameters, and naming the offending file in the `AgentDocumentMustBeNonemptyUtf8Lf` throw.

<!-- script-contract:begin -->
## Execution contract

Purpose: Stages canonical production agent resources into Core without repository development rules.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
