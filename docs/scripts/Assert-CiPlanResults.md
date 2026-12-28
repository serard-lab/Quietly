# Assert-CiPlanResults.ps1

<!-- script-source:begin -->
Source file: [`Assert-CiPlanResults.ps1`](../../scripts/Assert-CiPlanResults.ps1)
<!-- script-source:end -->

## Purpose and usage

Verifies actual jobs against the selective execution plan and saves a scoped receipt behind the stable Quietly required CI check.

```powershell
./scripts/Assert-CiPlanResults.ps1 -NeedsJson $needsJson -WhatIf
```

## Dependencies and side effects

Requires planning and source checks. Each selected product/smoke/tooling/companion-check/ReadyToRun job must succeed; unselected jobs must be skipped. Missing, failed or cancelled results reject the decision. The receipt explicitly has PublicationQualified=false. For a draft pull request the gate still checks the planned jobs, then saves a receipt with `QualificationMode: draft` and `Ready: false`; the workflow names that job `Quietly draft CI`, so the required check is not reported.

## Critical review

- The implementation in scripts/Assert-CiPlanResults.ps1 keeps executable orchestration in entry points and helper functions in libraries; imports do not start business operations.
- The `test/scripts` Pester tests cover generated membership, preview behavior, selective package consumption, malformed XML and selection; PSMutant judges the libraries. CompanionSmoke.Tests.psm1 exercises actual imports and native integration.
- Hosted Windows/Linux matrix and cache-transfer evidence must be read from the revision's CI artifacts; local checks do not establish unexecuted targets.

## Verdict

Explicit source-bound automation with a checked scope. Read the selected run's saved reports for qualification evidence.

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks workflow results against the selected plan and saves a scoped receipt.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
