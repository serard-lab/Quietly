# Assert-RunProfileMutationShards.ps1

<!-- script-source:begin -->
Source file: [`Assert-RunProfileMutationShards.ps1`](../../scripts/Assert-RunProfileMutationShards.ps1)
<!-- script-source:end -->

## Purpose and usage

```powershell
./scripts/Assert-RunProfileMutationShards.ps1 -ReportRoot ./artifacts/mutation-shards -Revision $env:GITHUB_SHA -OutputPath ./artifacts/mutation-complete/receipt.json
```

Requires two complete, source-identical run-profile mutation shards from the selected revision. No workflow or script of this repository currently produces these `run-profiles-mutation.json` reports: PSMutant replaced their campaign (see [Invoke-ScriptsMutation](Invoke-ScriptsMutation.md)), so the caller supplies them. The source-controlled catalogue determines every expected name; failed baselines, unknown/duplicate/missing mutants and outcomes other than Killed fail closed.

## Dependencies and side effects

Imports only `lib/MutationShards.psm1`; reads bounded UTF-8 JSON and the inert catalogue, hashes current inputs, and writes a new completion receipt only after acceptance. Existing receipts are not overwritten. WhatIf skips all reads, imports, directories and writes. No product build/import, native command, network or publication occurs.

## Critical review and verdict

`scripts/Assert-RunProfileMutationShards.ps1:1` separates artifact transport from catalogue acceptance. `test/scripts/integration/entrypoints/Assert-RunProfileMutationShards.Tests.ps1` runs it in a child process on the checkout: successful export, rejection without a receipt, an existing receipt and a no-write preview. The completion receipt establishes only the declared mutation catalogue, never platform/product release qualification.

<!-- script-library-boundary:begin -->
## Automation library boundary

This entry point contains no function definitions. Automation helpers are imported from `scripts/lib` with `-DisableNameChecking`; path composition uses `System.IO.Path`. Public parameters and the documented operation remain unchanged.

Direct library contracts: [MutationShards.psm1](lib/MutationShards.md).

See [the library index](README.md) and [RAC-PS-003 / RAC-PS-004](../README-automation-contracts.md) for dependency, preview and source-layout obligations.
<!-- script-library-boundary:end -->

<!-- script-contract:begin -->
## Execution contract

Purpose: Accepts only the complete run-profile mutation catalogue from matching isolated shards.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
