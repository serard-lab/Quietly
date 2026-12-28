# Invoke-GitHubRunWorker.ps1

<!-- script-source:begin -->
Source file: [`Invoke-GitHubRunWorker.ps1`](../../scripts/Invoke-GitHubRunWorker.ps1)
<!-- script-source:end -->

## Purpose and usage

This entry point preserves its parameters and defaults and forwards explicitly bound parameters, including standard preview options, to [Invoke-GitHubRunWorker.psm1](lib/Invoke-GitHubRunWorker.md), then exits with 1 when the returned state is not Success. See that library for the full operation, dependencies, examples, effects and validation limits.

## Dependencies and effects

Imports its local library using `-DisableNameChecking -ErrorAction Stop` and invokes `Invoke-QuietScriptInvokeGitHubRunWorker`. The library retains the original operation guards and output contract. Import alone does not run the operation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Read-only GitHub polling worker, with durable success/failure/cancellation/timeout reports.

Boundary: **Executable**. Preview API: **DelegatedShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
