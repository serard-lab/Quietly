# ToolingResults.psm1

<!-- script-source:begin -->
Source file: [`lib/ToolingResults.psm1`](../../../scripts/lib/ToolingResults.psm1)
<!-- script-source:end -->

## Purpose and usage

`Get-QuietToolingResults -NeedsJson $json` reads the four authoritative GitHub needs
entries and returns three results without I/O:

| Result | Members |
| --- | --- |
| FunctionalResult | script-tests, script-tests-alpine |
| MutationResult | script-mutation |
| CompletionResult | script-mutation-complete |

## Contract and dependencies

Each result is the worst of its members: failure, then cancelled, then skipped, then success.
Mutation execution and completion remain separate results, so failed execution differs from failed
catalogue verification. Unknown, empty, incorrectly typed or missing results become
failure. JSON input is limited to 65,536 characters and depth 16. No product module
or external dependency is loaded; import defines functions only.

## Review and validation

This helper trusts the needs object supplied by GitHub; it does not authenticate
caller-authored JSON. The qualification gate also requires the overall reusable
workflow to succeed, preserving setup and artifact failures.

Tests: `test/scripts/unit/lib/ToolingResults.Tests.ps1` checks every combination of each of two groups of three jobs (125 + 125
cases) against an independent worst-result oracle, and covers malformed and oversized needs documents, including
the exact 64 KiB limit, which is accepted. PSMutant
mutates the module against those tests (`test/scripts/psmutant.config.json`).
`test/scripts/integration/entrypoints/QualificationGate.Tests.ps1` runs `Assert-QualificationGate.ps1` over every
required-job result for All, Core and Git, with and without TTY, and over each required tooling result.
`Write-ToolingResults.ps1` is checked for its WhatIf preview and closed step output.
`test/scripts/integration/workflows/ToolingResultsWiring.Tests.ps1` checks the `tooling-ci.yml` outputs and their
`ci.yml` gate bindings.

<!-- script-contract:begin -->
## Execution contract

Purpose: Separates authoritative functional, mutation and completeness job results without accepting missing evidence.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

## Mutation

One mutant is declared equivalent in `test/scripts/psmutant.config.json`: `-ceq -> -eq` in `Get-QuietToolingResults`. Each member result is already one of four lowercase literals or `failure`, so a case-insensitive comparison selects the same members.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
