# Resource documentation generator

<!-- script-source:begin -->
Source file: [`Sync-ResourcesReadme.ps1`](../../scripts/Sync-ResourcesReadme.ps1)
<!-- script-source:end -->

## Usage

`./scripts/Sync-ResourcesReadme.ps1` checks; `-Apply -WhatIf` previews; `-Apply -Confirm` regenerates. `-SourceDirectory <dir>,…` names the directories, relative to the workspace root, whose PowerShell and C# sources are searched for resource references; it defaults to `scripts`, `src` and `test`, so scratch trees such as `.claude_tmp` (copies left by mutation slots, for instance) never reach the inventory.

## Dependencies and effects

Writes `docs/resources/README.md` after ShouldProcess. The default check reports `ResourcesReadmeStale` if the document differs. The generator uses the shared resource renderer and credits formatter. [ResourceDocumentation.psm1](lib/ResourceDocumentation.md) · [Sync-DocsCredits.psm1](lib/Sync-DocsCredits.md)

## Critical review and verdict

Source: [Sync-ResourcesReadme.ps1:23](../../scripts/Sync-ResourcesReadme.ps1#L23). A source-only inventory cannot prove binary readiness. Hashes of dependency readers/writers intentionally make their changes invalidate the document.

Verdict: suitable within the documented boundary; qualification evidence belongs in the companion test reports.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts [ResourceDocumentation.psm1](lib/ResourceDocumentation.md) and [Sync-DocsCredits.psm1](lib/Sync-DocsCredits.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

## Line endings

Fixed finding: line endings were normalized by replacing CRLF only, so a lone CR survived in LF-only output. They now go through [`ConvertTo-QuietLfText`](lib/TextLines.md) from [TextLines](lib/TextLines.md), the repository's shared line-ending rule, which also converts a lone CR and keeps every other character.

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks or regenerates docs/resources/README.md from resource locks and source references.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
