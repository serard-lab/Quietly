# CiPlanResults.psm1

<!-- script-source:begin -->
Source file: [`lib/CiPlanResults.psm1`](../../../scripts/lib/CiPlanResults.psm1)
<!-- script-source:end -->

## Purpose and usage

The engine mutation job may be skipped when the Windows coverage row outputs an empty `pending` array. Both coverage jobs and the mutation report must still succeed. Missing outputs require normal execution. The skip is accepted only when `run_engine_coverage` is exactly `true`: with `True` or `TRUE` the mutation matrix stays required, besides the `CiPlanOutputMissing` of the flag.

Checks that every actual workflow result agrees with the exact selective plan.

```powershell
Assert-QuietCiPlanResults -Needs $needs
```

## Dependencies and side effects

Planning outputs are closed boolean strings. The stable gate requires success from `plan` and `source-checks`, then success for each selected job and skipped for each unselected one.

| Job | Plan flag |
| --- | --- |
| `products` | `run_products` |
| `smokes` | `run_smokes` |
| `tooling-only` | `run_tooling` |
| `companion-checks` | `run_companion_checks` |
| `readytorun` | `run_readytorun` |
| `engine-coverage` | `run_engine_coverage` |
| `engine-coverage-report` | `run_engine_coverage` |
| `engine-mutation` | `run_engine_mutation` |
| `engine-mutation-report` | `run_engine_mutation` |

One flag starts the engine coverage of both hosts and the report that joins them, another the engine mutation batches and the report that merges them, so a missing or unknown flag is reported once for each of its two jobs. A coverage under its target skips the batches: the receipt then names the failed report and the skipped campaign.
`source-checks` runs every workspace check for every plan, a scripts-only one included.

Failure diagnostics collect every missing prerequisite, invalid planning flag, absent job and
scope/result mismatch in deterministic order. A failed product, tooling and ReadyToRun job
therefore appear together instead of hiding behind the first rejected result. Any issue still
throws before producing a successful receipt; skipped or incomplete required work never qualifies.

The `draft` output is required (`CiPlanOutputMissing: draft`). A draft plan selects no job: any selected job, or an image cache renewal, is rejected with `CiPlanDraftStartsCampaign: <job>`. Its receipt has `QualificationMode` `draft` and `Ready` false; a plan that is not a draft has `selected` and true. The receipt schema version is 2.

Image preparation must succeed when the plan requests a cache renewal (`CiPlanImageCacheRenewalRequired`), and when its `run_images` output is exactly `true` (`CiPlanImagesRequired`): a plan that prepares the images for a changed action of their preparation alone is not satisfied by a skipped job. A plan without that output asks for nothing. For other plans, the aggregated check accepts an omitted execution scope with a successful or skipped result and rejects a failed or cancelled job (`CiPlanJobFailed: images`). Product and ReadyToRun consumers also require successful preparation before running.

## Critical review

- The implementation in scripts/lib/CiPlanResults.psm1 keeps executable orchestration in entry points and helper functions in libraries; imports do not start business operations.
- The `test/scripts` Pester tests cover generated membership, preview behavior, selective package consumption, malformed XML and selection; PSMutant judges the libraries. CompanionSmoke.Tests.psm1 exercises actual imports and native integration.
- The empty matrix rule declares two equivalent mutants inline, both `-ceq -> -eq`: the job name is a key of the requirements table, which spells `engine-mutation` in one case only, and `[]` has no case variant. The third comparison of the rule, the coverage flag, is killed by the unit test of a flag in another case. Hosted run 52254779311 left these three mutants alive.
- Hosted Windows/Linux matrix and cache-transfer evidence must be read from the revision's CI artifacts; local checks do not establish unexecuted targets.

## Verdict

Explicit source-bound automation with a checked scope. Read the selected run's saved reports for qualification evidence.

<!-- script-contract:begin -->
## Execution contract

Purpose: Rejects failed, cancelled, missing or wrongly skipped jobs required by the selective plan.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
