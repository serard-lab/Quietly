# MutationShards.psm1

<!-- script-source:begin -->
Source file: [`lib/MutationShards.psm1`](../../../scripts/lib/MutationShards.psm1)
<!-- script-source:end -->

## Purpose and usage

Exports `Get-QuietMutationShard`, `Get-QuietRunProfileMutationIdentity`, `Assert-QuietMutationShard` and `Assert-QuietMutationShards`. Import is inert and has no product-engine dependency. Ordered catalogue entries are partitioned by ordinal modulo shard count; defaults select the full catalogue.

The aggregator requires exactly the expected shards, disjoint complete names, a green baseline for each, matching source hashes/revision and the qualification seed/iterations (61207/120). Only Killed is accepted; a score or successful process exit alone is insufficient. Source identity covers the run-profile entry points, every file of `scripts/lib`, the run-profile Pester tests and the catalogue, [`RunProfiles.Mutation.Catalogue.psd1`](../../../test/scripts/RunProfiles.Mutation.Catalogue.psd1).

`Assert-QuietMutationShard` validates one independently expected index/count against the authoritative catalogue, source hash/revision, green baseline, seed/iterations and exact Killed-only names. The report must retain its real Partial flag. The complete aggregator uses this validator for each shard, so accepting a partition does not waive the complete-union gate.

## Dependencies and side effects

PowerShell Core and .NET hashing; the trusted source-controlled catalogue is an inert data file. Partition/validation are pure; identity reads local files. No native execution, writes, network or product import occurs.

## Critical review and verdict

`scripts/lib/MutationShards.psm1:1` centralizes partitioning and completion without sharing workers or sandboxes. `test/scripts/unit/lib/MutationShards.Tests.ps1` checks complete and disjoint generated partitions, damaged or missing reports and the identity of every input.

Known gap: no script applies the catalogue, whose names alone decide acceptance. 21 of its 93 `From` anchors no longer occur in the current sources; a new producer must re-anchor them first.

<!-- script-contract:begin -->
## Execution contract

Purpose: Partitions an ordered, uniquely named catalogue without omitting or repeating a mutant.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

Read-only property projections use script blocks so metadata remains available during WhatIf; mutating operations retain their existing operation guards.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
