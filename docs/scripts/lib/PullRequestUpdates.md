# PullRequestUpdates.psm1

<!-- script-source:begin -->
Source file: [`lib/PullRequestUpdates.psm1`](../../../scripts/lib/PullRequestUpdates.psm1)
<!-- script-source:end -->

## Library boundary

Located at `scripts/lib/PullRequestUpdates.psm1`. Load with `Import-Module ([IO.Path]::Combine($root,'scripts/lib/PullRequestUpdates.psm1')) -DisableNameChecking -ErrorAction Stop`. Import defines functions and explicit dependencies without running business operations. Paths use `System.IO.Path`. Effects remain owned by the calling operation and its preview contract.

Explicit export surface:

```powershell
Export-ModuleMember -Function 'Invoke-QuietPullRequestTool','Send-QuietPullRequestUpdate'
```


## Purpose and usage

An explicit `-Description <markdown>` replaces the existing PR body through `gh pr edit --body-file` after verifying the exact pushed checkpoint. Unicode and LF are preserved in an owned temporary Markdown file removed in finally. Description editing remains explicit even when a checkpoint comment already exists. Without Description, no PR metadata is changed. The scoped offline regression covers preview, duplicate comments, Unicode and description replacement.

The open pull request must be unique. Its branch must match exactly and the 40 (SHA-1) or 64 (SHA-256) lowercase hexadecimal digits of its head must match the local revision. The 65,000-character comment limit includes the checkpoint marker and both line breaks.

`Send-QuietPullRequestUpdate -WorkspaceRoot $root -Remote origin -Branch fix/example [-Body $markdown]`
implements RAC-PR-001 for `Push-Workspace.ps1`. It resolves the selected GitHub remote, reads the one
existing open PR, verifies its head matches the local branch, and adds a checkpoint-marked comment
with GitHub CLI `pr comment --body-file` for `feature/*`, `fix/*`, `chore/*`, `release/*` and
`companion/*` branches. Non-GitHub remotes, other branch families, missing PRs and already-commented
checkpoints are explicit skips. Ambiguous PRs and changed heads are errors.

The default body lists the PR's current commits without claiming test success. Callers can supply
a reviewed body explaining concrete changes and actual validation. It never creates a PR or edits
another comment. `-WhatIf` returns before native calls, writes or network access; `-Confirm` guards
the operation. The temporary UTF-8/LF Markdown file is removed in `finally`.

## Dependencies and effects

`Invoke-QuietPullRequestTool` uses the existing `Invoke-CiProcess` administrative boundary, captures
at most 256 KiB of stdout metadata and enforces a 60-second timeout. Failed/truncated metadata
blocks commenting. Git/GitHub CLI and preconfigured credentials are required. No credentials are
read from `.env`, installed or changed. Comment writes use the explicitly selected remote repository.

## Review and validation limits

`test/scripts/unit/lib/PullRequestUpdates.Tests.ps1` mocks the native tool adapter inside this
module. A seeded property checks one comment per eligible checkpoint across feature, fix, companion
and release branches. It also checks that ineligible branch names
make no native calls. Other cases cover exact repository routing, Unicode summaries, previews,
absent or ambiguous PRs, checkpoint races, duplicate suppression, hostile remote URLs and native
failures. These are offline contract tests; they do not qualify GitHub
authentication or network availability. A network failure after GitHub accepts a comment may report
failure despite the posted comment; the checkpoint marker prevents duplication on a later attempt.

Fixed defect: the default comment body built its first line as `@('Pushed checkpoint `'+...+'`.','','Current PR commits:','')`. In PowerShell the comma operator binds tighter than `+`, so the following elements were appended to the first string and joined by spaces, flattening the heading, the blank lines and the commit list label onto one line. The first element is now parenthesized. `test/scripts/unit/lib/PullRequestUpdates.Tests.ps1` asserts the exact default body line by line.

Verdict: bounded, explicitly guarded PR reporting; it leaves push success/failure ownership to its caller.

Mutation: the `PullRequestUpdates` target declares as equivalent the two `File.Exists` guards in the temporary body file's `finally` block, because deleting an absent file is a no-op. The tests check the exact GitHub CLI call sequence and messages, BOM-free body bytes and the temporary file name. They also cover the 256 KiB, 60,000- and 65,000-character size boundaries and the WhatIf message.

## Line endings

Line endings are normalized through [`ConvertTo-QuietLfText`](TextLines.md) from [TextLines](TextLines.md), the repository's shared line-ending rule, instead of a local copy of the same CRLF and lone-CR replacement.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads bounded administrative Git/GitHub metadata through the CI process helper.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

The library imports Ci.Process explicitly. Its unit tests mock the native adapter inside this module's own scope; they perform no GitHub mutations.

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
