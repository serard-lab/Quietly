# Write-ToolingResults.ps1

<!-- script-source:begin -->
Source file: [`Write-ToolingResults.ps1`](../../scripts/Write-ToolingResults.ps1)
<!-- script-source:end -->

## Purpose and usage

`./scripts/Write-ToolingResults.ps1 -NeedsJson $env:TOOLING_NEEDS -OutputPath $env:GITHUB_OUTPUT`
exports independent functional, mutation-shard and catalogue-completeness results.
The tooling workflow runs its result job with `always()` after all four prerequisites:
script-tests, script-tests-alpine, script-mutation and script-mutation-complete. Core built without the Git
companion is a product job of ci.yml, which hands it to the gate as `-IndependenceResult`.
This step reports decisions; it never converts a failed prerequisite to success.

## Dependencies and effects

Imports [ToolingResults](lib/ToolingResults.md). Appends three closed result values
to the selected UTF-8/LF output file. Standard WhatIf returns before parsing or writing.
It starts no process and reads no credentials. Missing or malformed job fields become
failure; invalid or oversized JSON throws without producing outputs.

## Review and validation

The result job may itself be unavailable after cancellation or runner failure. The
calling gate rejects absent outputs and independently checks overall workflow success.
`test/scripts/unit/lib/ToolingResults.Tests.ps1` tests 250 result combinations, 125 for each of
two groups of three jobs. It also covers malformed and oversized input, and PSMutant
mutates `ToolingResults.psm1` against those assertions.
`test/scripts/integration/entrypoints/QualificationGate.Tests.ps1` runs this script for
its no-write preview and closed output, and the gate for its rejections and receipts.
Local fixtures do not qualify GitHub's hosted output propagation after cancellation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Writes separate tooling job results to the GitHub output file, including failed or incomplete prerequisites.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
