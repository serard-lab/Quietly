# Invoke-CiResultCache.ps1

<!-- script-source:begin -->
Source file: [`Invoke-CiResultCache.ps1`](../../scripts/Invoke-CiResultCache.ps1)
<!-- script-source:end -->

## Purpose and usage

Lets a pull request job skip work whose green result an earlier run of the same job context already holds, when no
change since that run reaches it. The composite actions `result-cache-use` and `result-cache-save` call it; the
decision itself is in [CiResultReuse.psm1](lib/CiResultReuse.md).

```powershell
# Key: the cache prefix of this job context and the key of this run attempt.
./scripts/Invoke-CiResultCache.ps1 -Action Key -Kind product -ContextJson '{"job":"linux","suite":"Git"}' -MatrixJson '{"rid":"linux-x64"}' -RunId 71 -RunAttempt 1 -OutputPath $env:GITHUB_OUTPUT
# Use: reuse what no change reaches, restore its evidence, write the reuse receipt.
./scripts/Invoke-CiResultCache.ps1 -Action Use -Kind product -ContextJson $context -MatrixJson $matrix -Job linux-linux-x64 -Subject '["Git"]' -CacheDirectory .cache/ci-results/linux-linux-x64 -EvidenceDirectory artifacts/reused-evidence -ReuseDirectory artifacts/result-reuse -Revision $env:GITHUB_SHA -OutputPath $env:GITHUB_OUTPUT -SummaryPath $env:GITHUB_STEP_SUMMARY
# Save: record what ran green, with what was reused.
./scripts/Invoke-CiResultCache.ps1 -Action Save -Kind script-tests -ContextJson $context -Job script-tests-ubuntu -Subject all -CacheDirectory .cache/ci-results/script-tests-ubuntu -ReportPath artifacts/script-tests/report.json -ReuseDirectory artifacts/result-reuse -Revision $env:GITHUB_SHA -RunId 71 -RunAttempt 1 -OutputPath $env:GITHUB_OUTPUT
```

| Action | Requires | Writes to `OutputPath` |
| --- | --- | --- |
| `Key` | `RunId`, `RunAttempt` | `prefix`, `key` (`<prefix><RunId>-<RunAttempt>`), `digest` |
| `Use` | `Job`, `Subject`, `CacheDirectory`, `ReuseDirectory`, `Revision`; `EvidenceDirectory` for every kind but `script-tests` | `reused`, `tests`, `run`, `run_count`, `reused_count` |
| `Save` | as `Use`, plus `RunId`, `RunAttempt`; `ReportPath` for `script-tests` | `saved` |
| `Plan` | `Job`, `Subject`, `CacheDirectory`, `EvidenceDirectory`, `ReuseDirectory`, `Revision`, `OutputPath` | pending rows and restored count for this native host |

A missing required value throws `CiResultParameterRequired: <name>` before any effect.

`Kind` names what the subjects are:

| Kind | `Subject` | Evidence kept with the result |
| --- | --- | --- |
| `product` | JSON array with the suite of the row | the evidence bundle of the row |
| `core-independence` | `["core-independence"]` | the reports of the job |
| `script-tests` | JSON array of test files relative to `test/scripts`, or `all` | automatic runs store group membership and hits |
| `engine-coverage` | `["Core"]` | host report and coverage points |
| `script-mutation` | JSON array of the mutation targets of one batch | the run directory of the batch |

The context is `ContextJson`, the matrix row of `MatrixJson` under `matrix_<name>`, and the runner image read from
the environment: `ImageOS`, `ImageVersion`, `RUNNER_OS`, `RUNNER_ARCH`. A nested value or an array throws
`CiResultContextInvalid`. Two jobs share results only when their whole context is equal.

`Use`:

- reads `entry.json` from the restored cache directory. An unreadable entry counts as invalid and reuses nothing;
- splits the subjects with `Get-QuietCiResultReuse` and prints the reason (`NoPreviousResult`, `PreviousResultInvalid`,
  `Reused`, `Affected`, `RunsWhole`, `CoverageGroups`, `ImpactUnavailable: …`, or a refusal of the evidence:
  `EvidenceMissing`, `MutationEvidenceInvalid`, `CoverageEvidenceInvalid`);
- evaluates `all` as a whole first. An automatic PR row, whose matrix has `workers` 0, that still has files to run
  also receives `coverage_plan`, the path of `coverage-plan.json` (`Files`, every test file, and `Groups`, the kept
  coverage groups). When the run is not reused as a whole (`RunsWhole`), `Get-QuietCiResultCoverageGroupReuse` keeps
  the groups whose every test file is reusable and whose commands lie in no changed library; the other files run
  again under coverage. When no group can be kept, the plan holds none and `Use` prints
  `every file is measured (CoverageGroupsUnavailable: <code>)`: a changed entry script, an unmeasured library or any
  other path that the measurement cannot see does that, as does a partition that cannot be proved
  ([codes](lib/CiResultReuse.md#coverage-groups)). A row with a checked worker count gets no plan and no group;
- checks `engine-coverage` with `Get-QuietCiResultEngineCoverage`: Core impact, the runner context, the source
  revision, the host and the hash of the points; a refusal is `CoverageEvidenceInvalid`;
- keeps script mutation batches whole. `Plan` takes the selected rows as `Subject` and the runner label as `Job`.
  `Get-QuietCiResultMutationPlan` decides each row; the script emits `pending_Linux` or `pending_Windows`, restores
  the reports that stand and records their origins;
- copies the cached evidence of a reused result into `EvidenceDirectory`, unless `Get-QuietCiResultEvidenceRefusal`
  names a refusal: the subjects then run;
- writes `ReuseDirectory/<Job>.json` (`SchemaVersion`, `Kind`, `Job`, `Digest`, `Revision`, `Results`) only when it
  reused something;
- `reused` is `true` only when every subject is reused. `tests` is `all` when a run of every script test reused
  nothing; otherwise the JSON array of the subjects left to run, on one line.

`Save` records nothing when nothing ran green. Otherwise it writes `entry.json` with the fresh results of this run and
the results the reuse receipt carried, and replaces `evidence/` with `EvidenceDirectory` for every kind but
`script-tests`. `Get-QuietCiResultFreshSubject` names the fresh results. For script tests, they are the green files
of a complete report among the subjects, also when other files failed. A coverage subject requires a successful report
at target with every file accounted for: green in this run, or carried with the group that measured it. An automatic
run records its measured groups. The other kinds are saved only after the job succeeded.
An engine coverage entry stores the host JSON and points. A mutation batch carries its `matrix-entry.json` and
the digest of `result.json` for use by the next matrix plan.

## Dependencies and side effects

Imports CiResultReuse, ScriptsImpact and WorkspaceJson. Runs `git ls-tree` in `WorkspaceRoot`, and through
`Get-QuietCiImpact` may evaluate projects with `dotnet msbuild`. Writes only `OutputPath`, `SummaryPath`, the reuse
receipt, the cache directory and the evidence directory. `-WhatIf` returns before every effect.

## Critical review

- A result is reused only under the pull request selection rules; see [CiResultReuse](lib/CiResultReuse.md). The
  qualification gate lists every reuse receipt and withholds `qualified_sha`: reuse never qualifies a delivery.
- `Use` must run before the NuGet cache in a job: a reused job restores no package, and the post step of
  `cache-nuget` would otherwise store an empty folder under the content key.
- Each run saves a new entry under its own key. Entries hold the listing of each tree they refer to (about 150 KB) and,
  for products, the evidence (1 to 7 MB). They share the 10 GB cache budget of the repository with the other caches.
- A reused script mutation batch uploads the report of the run that produced it under the artifact name of this run,
  which `script-mutation-complete` reads. Only the reuse receipt says that the report comes from an earlier run, and
  names that run and its revision.
- Tests: `test/scripts/integration/entrypoints/Invoke-CiResultCache.Tests.ps1` runs every action on a fixture commit of
  this working tree, in a child pwsh: the key, the required parameters, `-WhatIf`, a product recorded, reused after a
  docs change and run again after a Git change, a missing evidence and an unreadable entry, script test files
  recorded from a report and left out of the next run, a run of every script test reused with its coverage until a
  script test changes, coverage groups carried across a test edit, dropped for a changed library and all dropped for
  a changed entry script, and a script mutation batch reused with its report until a change reaches one of its
  modules.
- **Fixed defect, before any hosted run.** Commit 3df41772 decided inline, in this script, which coverage groups,
  engine coverage evidence, mutation evidence and fresh subjects to trust: about 80 lines that no coverage target and
  no PSMutant module reads. Those decisions are functions of [CiResultReuse.psm1](lib/CiResultReuse.md) now; the
  script keeps the reads, the copies and the outputs.

## Verdict

An entry point without logic of its own beyond file handling: every decision is in the tested library, and every path
fails toward running the job.

<!-- script-contract:begin -->
## Execution contract

Purpose: Finds, applies and records the green job results that a pull request run may reuse instead of running them again.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
