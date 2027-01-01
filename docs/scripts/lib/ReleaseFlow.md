# ReleaseFlow.psm1

<!-- script-source:begin -->
Source file: [`lib/ReleaseFlow.psm1`](../../../scripts/lib/ReleaseFlow.psm1)
<!-- script-source:end -->

Resumable release phases behind [Invoke-QuietRelease](../Invoke-QuietRelease.md). All effects go through injected callbacks (Git, commit, branch push, GitHub CLI), so the same code runs against the real tools and against owned test doubles.

## Purpose and usage

- `Invoke-QuietReleaseFlow` runs the phases `Prepare, Commit, Push, PullRequest, Merge, Tag, Restore`. Start parameters mirror [ReleaseTags](ReleaseTags.md) selection (`-Module`, `-Version`, `-Preview`, `-NextPreview`, `-LowerMinimum`) plus `-Merge`, `-PollSeconds`, `-TimeoutMinutes`, `-RequiredCheck`, `-Remote`, `-DeliveryBranch` and `-Repository`. `-Resume <receipt>` reuses the recorded request; `-Merge` may be added on resume.
- `Get-QuietReleaseCheckState` reduces `statusCheckRollup` to Success, Failure or Pending for the exact required check. A missing check is Pending, never green. Other checks are ignored.
- `Get-QuietReleasePullRequestDecision` is the pure decision: CLOSED or a head other than the release commit fails; MERGED with a merge commit tags; a red required check fails; a green check merges only with `-Merge`; everything else waits.
- `Wait-QuietReleaseInterval` waits in one-second slices so a stop is observed within about a second.
- `Read-QuietReleaseFlowState` / `Write-QuietReleaseFlowState` validate and atomically replace (temporary file and move) `artifacts/releases/<id>/release-flow.json`.

Prepare refuses an existing local or remote release branch and branches from the fetched delivery tip, never from the local delivery branch. Commit recomputes the selection with remote tags. When the delivery branch already carries the selected versions, Commit to Merge are Skipped and the observed tip is tagged. With `-LowerMinimum` a minimum left to lower still needs the commit; the receipt and the pull request list each one, and the Tag phase checks the merged files without that switch. Merge uses `gh pr merge --merge --match-head-commit`; it never uses `--admin` or `--auto`. Tag requires the merge commit on the fetched delivery branch, refuses tags created by someone else since the commit (`ReleaseVersionsDivergedSinceCommit`), then creates and atomically pushes only the selected tags.

## Receipt, interruption and resume

Each effect is written `Pending` before it starts and `Confirmed` after it is observed. Ctrl+C raises a pipeline stop: `catch` does not run, `finally` does. The `finally` block turns `Pending` into `Unknown`, sets `Interrupted` (or keeps `Failure`), writes the receipt, restores the original branch when no Git effect is in flight and prints the `-Resume` command through the host. Every Git switch, commit, push and tag effect runs through one in-flight wrapper, so the flag that blocks the restore is set and cleared in a single place. When the restore itself fails, the final message carries its error: `original branch restored=False (<error>)`. A hard kill leaves `Pending`, which resume treats like `Unknown`. A pipeline stop never reaches a PowerShell `catch` block, even when an effect throws `PipelineStoppedException` itself, so every error the `catch` block records is a failure.

```mermaid
stateDiagram-v2
    direction LR
    [*] --> Prepare
    Prepare --> Commit
    Commit --> Push
    Commit --> Tag: versions already on develop (Commit to Merge Skipped)
    Push --> PullRequest
    PullRequest --> Merge
    Merge --> Merge: Wait, poll again
    Merge --> Tag: MERGED with merge commit
    Tag --> Restore
    Restore --> [*]: Completed

    state "Each effect" as Effect {
        NotStarted --> Pending: receipt written before the effect
        Pending --> Confirmed: effect observed
        Pending --> Unknown: stop or failure (finally)
    }

    Merge --> Stopped: Ctrl+C, failure or timeout
    Tag --> Stopped: failure
    Stopped --> Reconcile: -Resume
    Reconcile --> Prepare: first phase not Confirmed or Skipped
    Reconcile --> Conflict: remote state differs from the receipt
    Conflict --> [*]: ReleaseResumeStateConflict
```

Resume refuses an invalid or completed receipt, another workspace and a dirty checkout, then reconciles each `Pending`/`Unknown` phase against reality before acting:

| Phase | Observation | Outcome |
|---|---|---|
| Prepare | local release branch | absent: NotStarted; at base: Confirmed; elsewhere: conflict |
| Commit | branch tip and its parent, manifests | at base: NotStarted; one commit on base with the recorded versions: Confirmed |
| Push | `ls-remote --heads` | absent: NotStarted; release commit: Confirmed |
| PullRequest | `gh pr list --head` | none: NotStarted; one: Confirmed; several: conflict |
| Merge | none | NotStarted: the loop observes the pull request before any merge, so an accepted merge is not repeated |
| Tag | peeled remote tags | none: NotStarted; all on the merge commit: Confirmed; partial: conflict |

## Review and validation

`test/scripts/integration/lib/ReleaseFlow.Tests.ps1` runs the flow against an owned repository, a private bare remote and a scripted GitHub double that creates real merge commits and enforces the required check. Each case builds its own repository. It covers WhatIf without effects, the nominal merge with annotated tags on a merge commit with two parents, a red check, a manual merge after a timeout and resume, tags created by someone else, already merged versions, and stops in a dedicated runspace (`PowerShell.Stop()`, the Ctrl+C path): during polling, within five seconds, and after GitHub accepted a merge without answering, followed by a hard-kill receipt.

`test/scripts/unit/lib/ReleaseFlow.Tests.ps1` covers the same library offline, with an in-memory repository, pull request and helper doubles. It checks the check-rollup reduction, every pull request decision, receipt validation and atomic replacement, and the orchestrator: the nominal merge, WhatIf, a dirty checkout, a non-GitHub remote, versions already delivered, an existing release branch, a red check, a timeout followed by a resume, an unknown push reconciled on resume, a merge commit outside the delivery branch and reused local tags. Fixed defect: on Windows the receipt was written with the CRLF line endings that ConvertTo-Json emits. It is now normalized to LF on every platform.

Fixed defect: the pull request template was read from `$PSScriptRoot/../../.github`, the checkout of the running scripts, instead of the released `WorkspaceRoot` (`scripts/lib/ReleaseFlow.psm1:226`). A copy of the scripts, such as a mutation slot, then failed before opening the pull request. The template now comes from `WorkspaceRoot/.github/pull_request_template.md`, as in [Merge-PullRequest](Merge-PullRequest.md), and the unit test asserts that this exact text reaches `New-QuietPullRequestBody`.

Fixed defect: after a failure or an operator stop, the final restore reported `restored=True` even when it left the checkout on the release branch because the working tree was dirty (`scripts/lib/ReleaseFlow.psm1:434-444`). It now reads the dirty state and the current branch first. A clean checkout already on its original branch, or switched back successfully, counts as restored. A dirty checkout stays where it stopped and is reported as not restored. The unit tests stop the flow with a real runspace `Stop()` both before and after the push, and cover the dirty, detached-HEAD and failed-switch cases.

Fixed defect: the pull request template was read before the guarded block, after the receipt had been written. A missing template then failed without recording the failure in the receipt, attaching the receipt path to the error or reporting the restore. It is now read first inside the guarded block. It is still read only while the pull request phase is neither confirmed nor skipped, so a resume after the pull request opened needs no template.

Fixed defect: `Write-QuietReleaseFlowState` left its sibling `release-flow.json.<guid>.tmp` file behind when the final replacement failed. The temporary file is now deleted in a `finally` block. A unit test watches the directory to check that exactly one temporary file named after the receipt is created.

Mutation: the `ReleaseFlow` target declares as equivalent the byte-order-mark flag of the strict read encoding and the platform-bound forms of the `$IsWindows` path comparison, one entry per platform. The tests stop the flow with a real runspace `Stop()` at five points: before any switch, during the switch, between the switch and the commit, during the push and during polling. They assert the exact receipt snapshot that follows each resume reconciliation (tags included), a phase left `Pending` by a hard stop, the multi-module branch name, description, pull request title and summary, the tag-by-tag comparison of committed tags, the `-WhatIf:$false -Confirm:$false` forwarded to each release effect, the BOM-free pull request description and a single merge request while GitHub still shows the pull request open. The deadline comparison `-ge` → `-gt` is declared equivalent: the deadline is always read again after a GitHub round trip, so the two instants are never equal. The former `-isnot [PipelineStoppedException]` test in `catch` was removed as unreachable code. The merge polling loop is a `do … while($again)` whose passes ask for the next one explicitly, and the test doubles allow at most 40 views and 40 waits. A mutant that breaks the loop's exit now fails the tests instead of polling until the mutation deadline.

## Line endings

Its JSON output is normalized to LF through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, instead of a local `Replace` chain. `ConvertTo-Json` escapes CR inside strings, so the written bytes are unchanged.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reduces a pull request status rollup to Success, Failure or Pending for one exact required check name.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
