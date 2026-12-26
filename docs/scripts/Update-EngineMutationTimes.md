# Update-EngineMutationTimes.ps1

<!-- script-source:begin -->
Source file: [`Update-EngineMutationTimes.ps1`](../../scripts/Update-EngineMutationTimes.ps1)
<!-- script-source:end -->

## Purpose and usage

Refreshes `build/engine-mutation-times.json`, the seconds that the mutants of each C# engine source take. [Measure-EngineQualification.ps1](Measure-EngineQualification.md) balances its mutation batches with it. Run it when [Get-EngineMutationDrift.ps1](Get-EngineMutationDrift.md) shows batches far from their prediction, or after an engine source is added or split.

```powershell
gh run download <run-id> -R <owner>/<repository> -p '*engine-mutation-Windows-batch*' -D ./.claude_tmp/engine-mutation
./scripts/Update-EngineMutationTimes.ps1 -ReportRoot ./.claude_tmp/engine-mutation | Sort-Object Seconds -Descending
./scripts/Update-EngineMutationTimes.ps1 -ReportRoot ./.claude_tmp/older-run,./.claude_tmp/newer-run
```

| Options | Behavior |
| --- | --- |
| `ReportRoot` | Downloaded batch artifacts, or report files. Every `engine-qualification.json` below a directory is read. One root per CI run, the newest last. |
| `WorkspaceRoot` | Checkout whose table is written. It must hold every source the reports name. Defaults to the parent of `scripts/`. |

A report gives the time of its batch, not of each source. The script shares that time among the sources of the batch in proportion to their current weights: the seconds of the table, else an estimate from the size. The time of a batch of one source is therefore exact. Runs that group the sources otherwise tell the rest apart: the times are scaled to each batch in turn, ten times over, so the batches of the last root are met exactly and the others nearly. A source that no report measures keeps its entry; an entry whose source is gone is dropped.

It returns one `{File, Previous, Seconds}` object per measured source, by path. A batch that failed, or whose report holds no `TestedSeconds`, is named in a warning and skipped. Errors, each before any write: `EngineMutationTimesInputMissing`, `EngineMutationTimesInputMalformed`, `EngineMutationTimesUnmeasured`, `EngineMutationTimesSourceUnknown`, `EngineMutationTimesSourceRepeated`, `EngineMutationTimesMalformed`.

## Dependencies and side effects

Imports `lib/EngineQualification.psm1` (the engine sources) and [EngineMutationTimes.psm1](lib/EngineMutationTimes.md). Runs `git` (read-only) to list the sources. Writes only `build/engine-mutation-times.json`; downloads, commits and publishes nothing. `-WhatIf` returns before any import, read or write.

A new table moves sources between batches. The next campaign mutates again each batch whose sources changed; a batch with the same sources can still be reused, because the table is not an input of the reuse.

## Critical review and verdict

- **An estimate inside a batch.** The share of each source of a mixed batch is only as good as its current weight, until a campaign groups it otherwise.
- **By hand, on purpose.** Every job of a run must compute the same split, and a split that followed each run would prevent the reuse of the reports. The table is therefore a reviewed file, not a cache.
- **One kind of host.** Times of another machine or another number of workers are on another scale: refresh from CI runs only.
- **Sources as they are now.** A report from before a source was split or rewritten would credit the old time to the new source. Leave such runs out.

Tests:

- `test/scripts/unit/lib/EngineMutationTimes.Tests.ps1`: the shares, the kept and dropped entries, the exact text of the table, every refusal, generated totals, and two campaigns that agree or contradict each other.
- `test/scripts/integration/entrypoints/Update-EngineMutationTimes.Tests.ps1`: a refresh in a child process, and a `-WhatIf` and a malformed report that leave the table unchanged.

<!-- script-contract:begin -->
## Execution contract

Purpose: Refreshes build/engine-mutation-times.json, which balances the engine mutation batches, from the batch reports of one or more CI runs.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
