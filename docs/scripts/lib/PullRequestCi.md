# PullRequestCi.psm1

<!-- script-source:begin -->
Source file: [`lib/PullRequestCi.psm1`](../../../scripts/lib/PullRequestCi.psm1)
<!-- script-source:end -->

Reads the current PR identity and options via GitHub CLI. `Test-QuietPullRequestCiSelection` compares the normalized selection, the draft state and exact revisions with a plan or receipt: the evidence of a draft run never matches a pull request that is ready for review, and evidence saved before the draft state was recorded reads as not draft. `Assert-QuietPullRequestCiEvidence` requires a successful latest associated PR run and its matching receipt, then rereads the PR before scripted merge. A run that concluded `skipped` is ignored: it is the run of a title-only edit, which executes no job and replaces no evidence. These reads require access to GitHub Actions and the PR.

Snapshot hashes must be 40 (SHA-1) or 64 (SHA-256) lowercase hexadecimal digits. Branch names, workflow states, event names, check links and receipt identifiers are compared with their exact casing. The check uses the highest eligible run ID and its own attempt. A newer failed run blocks the merge even if an earlier run passed.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads the CI-relevant state of an open GitHub pull request.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
