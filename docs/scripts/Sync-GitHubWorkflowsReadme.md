# Sync-GitHubWorkflowsReadme.ps1

<!-- script-source:begin -->
Source file: [`Sync-GitHubWorkflowsReadme.ps1`](../../scripts/Sync-GitHubWorkflowsReadme.ps1)
<!-- script-source:end -->

## Purpose and usage

Checks or regenerates `docs/ci/github/README.md` and generated job/dependency blocks in `script-<workflow-basename>.md`. Each block links to its workflow YAML and to documentation for the literal scripts it identifies.

```powershell
./scripts/Sync-GitHubWorkflowsReadme.ps1
./scripts/Sync-GitHubWorkflowsReadme.ps1 -Apply -WhatIf
./scripts/Sync-GitHubWorkflowsReadme.ps1 -Apply -Confirm
```

WorkspaceRoot defaults to the repository root. Default mode is read-only and fails on stale content. Apply writes only generated blocks and the index, guarded per destination by ShouldProcess. It never creates missing authored workflow docs or updates their workflow-source-sha256 receipts. Review the corresponding doc and set its receipt to the actual Get-FileHash SHA-256 before regeneration. Required authored sections: Purpose, Triggers, Scripts and effects, Validation and limits.

## Parser prerequisite

WorkflowDocumentation calls Ensure-QuietResource to verify and, if necessary, selectively restore the pinned YamlDotNet payload through ShouldProcess. No preceding GitHub step is required. WhatIf performs no restoration and cannot parse with a missing dependency. An incompatible loaded assembly requires a fresh process.

## Dependencies and side effects

Uses the WorkflowDocumentation library and its checksum-pinned YamlDotNet resource. Apply writes UTF-8/LF Markdown only. It validates every document before starting writes. WhatIf reports pending generated writes. [WorkflowDocumentation](lib/WorkflowDocumentation.md)

## Critical review

- scripts/Sync-GitHubWorkflowsReadme.ps1:22 blocks unreviewed source drift before regeneration; Apply cannot silently requalify a changed workflow.
- The generated graph/table compares exactly against parsed YAML. Authored semantics still require review; the gate does not prove workflow correctness or render the diagram graphically.
- `test/scripts/integration/entrypoints/Sync-GitHubWorkflowsReadme.Tests.ps1` covers no-write preview, regeneration, literal dependency edges, graph/receipt/heading/index/source drift and malformed YAML.

## Verdict

Regenerable structural documentation with separate authored review receipts, used by local/commit/GitHub checks.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts [WorkflowDocumentation.psm1](lib/WorkflowDocumentation.md) and [Sync-DocsCredits.psm1](lib/Sync-DocsCredits.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

## Line endings

Fixed finding: line endings were normalized by replacing CRLF only, so a lone CR survived in LF-only output. They now go through [`ConvertTo-QuietLfText`](lib/TextLines.md) from [TextLines](lib/TextLines.md), the repository's shared line-ending rule, which also converts a lone CR and keeps every other character.

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks workflow documentation receipts, generated job graphs and the regenerable GitHub index.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- grouped-layout-review:begin -->
## Grouped workspace contract

Reviewed source: scripts/Sync-GitHubWorkflowsReadme.ps1:1. Module identities are resolved through the catalogue while physical source/test paths live below src/<group>/. Dependencies remain explicit and imports do not execute business operations.

Build-Workspace supports verified reuse and explicit affected Project paths. New-CiImpactPlan emits separate build/full/smoke selections and reason chains. Cache presence never replaces source, payload, configuration and target verification. The global release check name and publication requirements remain unchanged.

See the [layout and selective-CI contract](
../README-companion-layout-and-ci.md
).
<!-- grouped-layout-review:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
