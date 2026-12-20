# Assert-QualificationReceipt.ps1

<!-- script-source:begin -->
Source file: [`Assert-QualificationReceipt.ps1`](../../scripts/Assert-QualificationReceipt.ps1)
<!-- script-source:end -->

Reused All receipts must additionally contain Performance=success and boolean PerformanceRequired=true. Legacy receipts without these fields and reports skipped/failed for the same revision are rejected. Same-run/attempt identity, complete All scope, platform results and explicit TTY exclusion remain mandatory. The optimization regression covers damaged performance fields alongside revision/attempt mismatches; accepting an old unprofiled receipt cannot bypass the restored matrix report gate.

## Purpose

Reuses an existing All qualification only within the same GitHub run, attempt and exact SHA. An input SHA alone never bypasses qualification.

## Usage

The publication workflow downloads `serard-lab-quietcli-qualification-gate` from the current run, then supplies `ReceiptPath`, `Revision`, `RunId`, `RunAttempt` and `OutputPath`. Manual releases without an existing receipt still execute the full qualification workflow.

## Dependencies

PowerShell 7.7+, strict UTF-8 and System.Text.Json. No native process, product engine, credential, network request or Gallery secret is required.

## Side effects

Appends `qualified_sha` to the selected GitHub output file only after successful validation. `-WhatIf` performs no read or write. Inputs are bounded to 16 KiB; links, duplicate fields and non-object JSON are rejected.

## Findings

Requires a boolean successful decision, Suite All, successful Windows/Linux, the explicit GitHub TTY exclusion, and matching run/attempt/revision. `ReusedResults` must be an empty array: a receipt that lists a reused result, or has no such list, is rejected, because a result reused from an earlier run never qualifies a delivery. Tests damage every required field, fuzz malformed JSON and exercise a revision-check mutation. Receipt transport uses download-artifact's current-run default, without a caller-selected external run ID.

## Verdict

Suitable for deduplicating trusted same-run publication orchestration. The receipt is not a signature or transferable qualification of a different run or revision.

<!-- script-contract:begin -->
## Execution contract

Purpose: Accepts an All qualification receipt only for this exact revision and workflow attempt, with no reused result.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
