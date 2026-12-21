# Script effect and preview inventory

<!-- script-source:begin -->
Source file: [`lib/ScriptReview.psm1`](../../../scripts/lib/ScriptReview.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/ScriptReview.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/ScriptReview.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Get-QuietScriptReview','Get-QuietScriptReviewReadme'
```


## Usage

imported and call `Get-QuietScriptReview -WorkspaceRoot <root>`. `Get-QuietScriptReviewReadme -WorkspaceRoot <root> -Entries <rows>` renders rows that a review already returned; without `-Entries` it runs the review itself.

## Dependencies and effects

Inspects every scripts/**/*.ps1 and *.psm1 with the PowerShell AST, searched through [AstSearch.psm1](AstSearch.md); classifies executable, library, profile and read-only boundaries. Returns purpose from comment-based help and declared preview APIs without executing inspected code.

## Critical review and verdict

Source: [ScriptReview.psm1:16](../../../scripts/lib/ScriptReview.psm1#L16). Static guard presence is not behavioral qualification. Library functions retain their own effect boundaries; an unguarded internal function is not independently qualified for direct mutating use.

Verdict: suitable within the documented boundary; qualification evidence belongs in the companion test reports.

## .NET tooling review

DotNet library initializers are classified by ScriptShouldProcess rather than waived as legacy. The generated preview review must be refreshed after a library export or guard changes; this remains static evidence, not proof of runtime reversibility.

`Test-TestCaseMetadata` is also explicitly read-only. Its checks must execute under inherited WhatIf, including commit previews. The generator must not insert a whole-operation guard that silently skips validation; `TestCaseMetadata.Tests.ps1` verifies the review classification and rejects damaged catalogues in normal and preview contexts. Its hash-bound policy exception is reviewed separately from this effect inventory.

`Test-PowerShellSources` has the same read-only boundary. Its shared syntax/help
validation must run against the prepared index even during commit WhatIf. The
PowerShellSources regression verifies this classification and proves that an
unstaged repair cannot conceal a staged defect. The generator never inserts an
operation guard into that observer; its hash-bound exception remains separate.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reviews every automation script and its declared effect boundary using the PowerShell AST.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
