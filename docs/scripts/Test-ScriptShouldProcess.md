# Test-ScriptShouldProcess.ps1

<!-- script-source:begin -->
Source file: [`Test-ScriptShouldProcess.ps1`](../../scripts/Test-ScriptShouldProcess.ps1)
<!-- script-source:end -->

## Purpose and usage

Read-only RaC gate: ./scripts/Test-ScriptShouldProcess.ps1 [-WorkspaceRoot <root>]. Loads ScriptShouldProcess.ps1 and applies build/script-shouldprocess.json. A new unclassified executable script fails; missing/stale exception metadata fails.

## Dependencies and side effects

Uses the PowerShell AST and checked-in policy. In a Git checkout it skips the paths Git ignores, listed with `git ls-files`. Does not execute inspected scripts or change files. This gate itself has a hash-bound read-only exception rather than cosmetic WhatIf/Confirm switches.

## Critical review

- scripts/Test-ScriptShouldProcess.ps1:13 delegates to one shared policy implementation.
- Reports guarded scripts, function-only libraries, reviewed read-only entry points and unqualified legacy files separately. Those counts are not proof that all side effects are guarded at runtime.
- The shared campaign tests generated contracts, a malformed corpus, no-write execution and targeted mutations. Add runtime WhatIf tests for each newly mutating entry point.

## Verdict

Blocking new-script API check in the common commit/GitHub registry; never a blanket qualification of legacy scripts.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [ScriptShouldProcess.psm1](lib/ScriptShouldProcess.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Read-only RaC gate for standard WhatIf/Confirm support on new executable PowerShell scripts.

Boundary: **ReadOnly**. Preview API: **Unclassified**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
