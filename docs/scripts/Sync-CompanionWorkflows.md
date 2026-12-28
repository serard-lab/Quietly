# Sync-CompanionWorkflows.ps1

<!-- script-source:begin -->
Source file: [`Sync-CompanionWorkflows.ps1`](../../scripts/Sync-CompanionWorkflows.ps1)
<!-- script-source:end -->

## Purpose and usage

Checks that every solution group has a companion profile, that declared companion paths exist and that companion images follow the overlay rule, then checks or regenerates the companion checkboxes of the pull request template.

```powershell
./scripts/Sync-CompanionWorkflows.ps1 -Apply -WhatIf
```

## Dependencies and side effects

`-Apply` writes only `.github/pull_request_template.md`. No workflow is generated: every companion is qualified by `ci.yml` through the planner.

A run that checked or synchronized returns one result, `Check='CompanionWorkflows'` and `State='Success'`. A previewed `-Apply` returns nothing. [The check registry](Invoke-WorkspaceChecks.md#states-under--whatif) reads that result as the evidence that the check ran: the default mode still checks under `-WhatIf`, and is reported as a success there.

## Critical review

- The implementation in scripts/Sync-CompanionWorkflows.ps1 keeps executable orchestration in entry points and helper functions in libraries; imports do not start business operations.
- The `test/scripts` Pester tests cover generated membership, preview behavior, selective package consumption, malformed XML and selection; PSMutant judges the libraries. CompanionSmoke.Tests.psm1 exercises actual imports and native integration.
- Hosted Windows/Linux matrix and cache-transfer evidence must be read from the revision's CI artifacts; local checks do not establish unexecuted targets.

## Verdict

Explicit source-bound automation with a checked scope. Read the selected run's saved reports for qualification evidence.

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks companion profiles, paths and images, and checks or synchronizes the pull request checklist.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
