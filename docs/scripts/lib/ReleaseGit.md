# ReleaseGit.psm1

<!-- script-source:begin -->
Source file: [`lib/ReleaseGit.psm1`](../../../scripts/lib/ReleaseGit.psm1)
<!-- script-source:end -->

## Purpose and usage

The Git access shared by the two release operators, [Invoke-QuietRelease.psm1](Invoke-QuietRelease.md) and [New-QuietPreviewTag.psm1](New-QuietPreviewTag.md). Each operator binds its own label and failure code in a one-line adapter; the bounds and the staging rule live here once.

| Export | Contract |
| --- | --- |
| `Invoke-QuietReleaseGitOperation` | Runs `git` with the exact `-Arguments` through `quiet -AsObject -C <Label> -WorkingDirectory <WorkspaceRoot> -RecordDelimiter LF`. Standard error is ignored and empty standard output lines are dropped; CR/LF are trimmed. Returns `{Value, HasOutput, Lines, Bytes}`: the first line, whether any line came, every retained line and their UTF-8 byte count. More than 50 000 lines or 4 MiB throws `ReleaseGitMetadataLimitExceeded`; a first line over 4096 characters throws `ReleaseGitValueTooLong`. A failed outcome, a non-zero exit, an incomplete source or analysis, or any error throws `<FailureCode>: <subcommand>; <outcome>. No retry was attempted.` Every parameter is mandatory. |
| `Add-QuietReleaseCommitPaths` | Asks the given `-GitCommand` for `diff --name-only HEAD`; any changed path outside `-Paths` (compared case-sensitively) throws `ReleaseUnrelatedChangesBeforeCommit` before anything is staged. Otherwise it runs `add -- <Paths>`. |

```mermaid
flowchart LR
    R[Invoke-QuietRelease: release-flow / ReleaseFlowGitFailed] --> O[Invoke-QuietReleaseGitOperation]
    P[New-QuietPreviewTag: preview-tag / PreviewTagGitFailed] --> O
    O --> Q[quiet -FilePath git]
    R --> S[Add-QuietReleaseCommitPaths]
    P --> S
    S -->|diff, add| O
```

## Dependencies and side effects

Calls the `quiet` alias of the product facade, which the callers import into the global scope beforehand; the module imports nothing itself and its import has no effect. The Git commands it runs are the caller's: only `Add-QuietReleaseCommitPaths` chooses its own (`diff` and `add`), and `add` changes the index.

## Critical review and verdict

- Fixed finding: this code was duplicated line for line in `Invoke-QuietRelease.psm1` (`Invoke-QuietReleaseGit` and its commit closure) and `New-QuietPreviewTag.psm1` (`Invoke-QuietPreviewGit` and its commit closure), so a bound or staging rule could drift between the release flow and the tag operator. Only the label and the failure code differed. The over-long first value now throws `ReleaseGitValueTooLong` for both callers; the tag operator formerly threw `PreviewTagValueTooLong`.
- The metadata bound is checked before a line is retained, so the 50 001st line or the byte that crosses 4 MiB fails the operation; nothing is truncated silently.
- The staging rule compares paths case-sensitively, as Git reports them: a case variant of an allowed path counts as an unrelated change.

Verdict: fit for purpose; a small cohesive module with an explicit contract.

## Tests

- [`unit/lib/ReleaseGit.Tests.ps1`](../../../test/scripts/unit/lib/ReleaseGit.Tests.ps1) replaces `quiet` with a module-scoped double: exact facade arguments, first value, CR/LF trimming, ignored standard error, UTF-8 byte counts, the exact 4096-character, 50 000-line and 4 MiB boundaries on both sides, every failure signal with the caller's code and a single call, mandatory parameters, and the staging rule (allowed paths, nothing changed yet, unrelated or case-variant changes refused before staging).
- The callers' tests (`Invoke-QuietRelease.Tests.ps1`, `New-QuietPreviewTag.Tests.ps1`) mock `quiet` in this module and check their own label, failure code and commit refusal.
- Mutation target `ReleaseGit`, `Break` 100.

<!-- script-contract:begin -->
## Execution contract

Purpose: Runs one explicit Git operation of a release script, retaining bounded metadata lines, first value and output presence.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
