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
| `Use` | `Job`, `Subject`, `CacheDirectory`, `ReuseDirectory`, `Revision`; `EvidenceDirectory` for `product` and `core-independence` | `reused`, `tests`, `run`, `run_count`, `reused_count` |
| `Save` | as `Use`, plus `RunId`, `RunAttempt`; `ReportPath` for `script-tests` | `saved` |

A missing required value throws `CiResultParameterRequired: <name>` before any effect.

The context is `ContextJson`, the matrix row of `MatrixJson` under `matrix_<name>`, and the runner image read from
the environment: `ImageOS`, `ImageVersion`, `RUNNER_OS`, `RUNNER_ARCH`. A nested value or an array throws
`CiResultContextInvalid`. Two jobs share results only when their whole context is equal.

`Use`:

- reads `entry.json` from the restored cache directory. An unreadable entry counts as invalid and reuses nothing;
- splits the subjects with `Get-QuietCiResultReuse` and prints the reason (`NoPreviousResult`, `PreviousResultInvalid`,
  `Reused`, `Affected`, `ImpactUnavailable: …`, or `EvidenceMissing` when a product or core-independence entry has no
  evidence). A script-tests `Subject` of `all` measures the coverage, which needs every file: it reuses nothing, with
  the reason `CoverageRun`;
- copies the cached evidence of a reused result into `EvidenceDirectory`;
- writes `ReuseDirectory/<Job>.json` (`SchemaVersion`, `Kind`, `Job`, `Digest`, `Revision`, `Results`) only when it
  reused something;
- `reused` is `true` only when every subject is reused. `tests` is the `Subject` as received when nothing was reused;
  otherwise the JSON array of the subjects left to run.

`Save` records nothing when nothing ran green. Otherwise it writes `entry.json` with the fresh results of this run and
the results the reuse receipt carried, and replaces `evidence/` with `EvidenceDirectory` for products and
core-independence. For script tests, the fresh results are the green files of a complete report among the subjects,
also when other files failed.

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
- Tests: `test/scripts/integration/entrypoints/Invoke-CiResultCache.Tests.ps1` runs every action on a fixture commit of
  this working tree, in a child pwsh: the key, the required parameters, `-WhatIf`, a product recorded, reused after a
  docs change and run again after a Git change, a missing evidence and an unreadable entry, and script test files
  recorded from a report and left out of the next run.

## Verdict

An entry point without logic of its own beyond file handling: the decision is in the tested library, and every path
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
