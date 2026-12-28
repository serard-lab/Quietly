# Update-GitHubActions.ps1

<!-- script-source:begin -->
Source file: [`Update-GitHubActions.ps1`](../../scripts/Update-GitHubActions.ps1)
<!-- script-source:end -->

## Purpose and usage

This entry point preserves its parameters and defaults and forwards explicitly bound parameters, including standard preview options, to [Update-GitHubActions.psm1](lib/Update-GitHubActions.md). See that library for the full operation, decision rules, dependencies, effects and validation limits.

```powershell
./scripts/Update-GitHubActions.ps1                                   # report only
./scripts/Update-GitHubActions.ps1 -Apply -WhatIf                    # preview each update
./scripts/Update-GitHubActions.ps1 -Apply -Confirm                   # ask once per update
./scripts/Update-GitHubActions.ps1 -Apply -RefreshWorkflowReceipts -Confirm:$false
./scripts/Update-GitHubActions.ps1 -Include 'actions/*' -Exclude 'actions/cache'
```

The script checks block-style `uses:` references in GitHub workflows and composite actions against each action repository’s latest GitHub release. A commit pin stays a commit pin and its version comment follows the release tag. Text inside YAML block scalars such as `run: |` is left intact.

`-Apply` (alias `-Appy`) writes the proposed updates. Combine it with `-WhatIf` to preview the paths, including the documentation receipt when `-RefreshWorkflowReceipts` is selected. Set `GH_TOKEN` or `GITHUB_TOKEN` to authenticate the read-only GitHub requests. Use `-ReleaseCatalogPath` for an offline run.

## Dependencies and effects

Imports its local library using `-DisableNameChecking -ErrorAction Stop` and invokes `Invoke-QuietScriptUpdateGitHubActions`. The library retains the operation guards and output contract. Import alone does not run the operation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reports, and with -Apply writes, the latest release of every action referenced by the GitHub workflows and composite actions.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
