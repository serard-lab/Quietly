# Merge-PullRequest.psm1

<!-- script-source:begin -->
Source file: [`lib/Merge-PullRequest.psm1`](../../../scripts/lib/Merge-PullRequest.psm1)
<!-- script-source:end -->

`Invoke-QuietMergePullRequest` implements the [standalone merge command](../Merge-PullRequest.md). It accepts open, same-repository work-branch PRs targeting `develop`. It requires a green `Quietly required CI` and sends `--match-head-commit` with the verified revision. GitHub still enforces its repository settings and branch protections. The result has a `Merged` state only when GitHub reports a completed merge for that head. When deletion is requested, `BranchDeleted` confirms absence on GitHub and locally. A dirty source checkout or an advanced local source ref blocks deletion before the merge. A failure after GitHub merges is reported separately.

Before the squash merge, the library reads the live `develop` SHA and fetches both exact Git revisions for the history check. The PR head must contain that base and have no merge commits ahead of it. The library reads the base again immediately before invoking `gh pr merge --squash --match-head-commit`. A branch requiring a rebase must receive fresh CI for the rebased head.

`Invoke-QuietCommitPullRequest` is used by [Commit-Workspace.ps1](../Commit-Workspace.md). It finds the unique existing PR for the current branch, pushes the exact new revision through `Push-Workspace.ps1`, and waits up to 120 seconds for GitHub to register its Companions run. The run must match the PR, branch, event and SHA. A run that concluded `skipped`, the run of a title-only edit, is never selected. The PR's check links can establish association when GitHub omits the PR list in the run metadata. The module launches `Watch-GitHubRun.ps1` and calls the squash merge operation only when requested and the exact run succeeds.

`Invoke-QuietPublishPullRequest` implements [Publish-WorkspacePullRequest.ps1](../Publish-WorkspacePullRequest.md). It composes the reviewed checklist, verifies the commit and its CI plan, and publishes it through the existing commit, push and PR scripts. It switches to `develop` before monitoring the exact PR head. It verifies the required check and CI receipt before the fast-forward-only pull. A failure reports the phase and the references available for human follow-up.

Publication expands the checklist from `build/companions.yaml` and applies explicit switch values to the selection in the supplied description. It pins the guide links to the verified commit. The description on an existing PR is updated before the branch push so the new revision runs with the requested checks.

Preflight checks that the original HEAD is a lowercase hexadecimal Git revision of 40 (SHA-1) or 64 (SHA-256) digits before calling the commit script. An invalid starting revision raises `WorkspacePullRequestCommitNotVerified`. Publication compares the returned branch, SHA, body and success state with their exact expected spelling.

The operations use the bounded Git/GitHub adapter and standard preview guards. Unit tests use offline module-bound doubles for GitHub and entry points. The integration preview exercises the real entry points.

<!-- script-contract:begin -->
## Execution contract

Purpose: Identifies the GitHub repository shared by the remote's fetch and push URLs.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 3.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
