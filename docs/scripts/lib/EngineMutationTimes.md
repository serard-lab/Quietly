# EngineMutationTimes.psm1

<!-- script-source:begin -->
Source file: [`lib/EngineMutationTimes.psm1`](../../../scripts/lib/EngineMutationTimes.psm1)
<!-- script-source:end -->

## Purpose

The measured mutation time of each C# engine source, kept in `build/engine-mutation-times.json`, and the weights that balance the mutation batches with it.

## Usage

```powershell
Import-Module ./scripts/lib/EngineMutationTimes.psm1 -DisableNameChecking
Read-QuietEngineMutationTimes -WorkspaceRoot .
```

| Function | Role |
| --- | --- |
| `Read-QuietEngineMutationTimes` | the table as a case-sensitive dictionary from path to seconds, empty without a file; refuses a malformed one (`EngineMutationTimesMalformed`) |
| `Get-QuietEngineMutationWeights` | the weight of each source: its seconds, else its size at the average rate of the listed sources, one second at least; bytes when the table names none of them. Whole numbers, so every host computes the same split |
| `Get-QuietEngineMutationDrift` | the predicted and the measured seconds of each batch report ([Get-EngineMutationDrift.ps1](../Get-EngineMutationDrift.md)) |
| `Update-QuietEngineMutationTimes` | fits the time of each source to the batch reports of one or more campaigns and rewrites the table ([Update-EngineMutationTimes.ps1](../Update-EngineMutationTimes.md)) |

The table holds `SchemaVersion` 1 and `Files`, whole seconds of at least 1 by workspace path. The seconds are those of a CI batch from the start of its first mutant, without its builds and its coverage, which every batch pays alike.

## Dependencies

`TextLines.psm1`. No process and no network.

## Side effects

`Update-QuietEngineMutationTimes` writes the table once every report is read and accepted. The other functions only read.

## Findings

- DESIGN: an entry whose source is gone is ignored by the split and dropped by the next refresh. It does not fail a run.
- DESIGN: a new source without an entry is weighed by its size, which predicts its time poorly. Refresh the table when a batch grows long.

## Verdict

Small and deterministic, with its refusals tested by code. Ready for use.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads the seconds that the mutants of each engine source took, from build/engine-mutation-times.json.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
