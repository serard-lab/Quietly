# New-QuietRelease.ps1

<!-- script-source:begin -->
Source file: [`New-QuietRelease.ps1`](../../scripts/New-QuietRelease.ps1)
<!-- script-source:end -->

## Purpose and usage

One command for a release. It updates the version in the `.psd1` of each selected module, lowers every declared minimum that is above the new version, then runs the [Invoke-QuietRelease](Invoke-QuietRelease.md) flow to the pushed tags.

```powershell
./scripts/New-QuietRelease.ps1 -Version 0.0.1 -Preview '' -WhatIf
./scripts/New-QuietRelease.ps1 -Version 0.0.1 -Preview '' -Merge
./scripts/New-QuietRelease.ps1 -Module Git -Version 0.0.1 -Preview next -Merge
```

| `-Preview` | Version released for `-Version 0.0.1` |
|---|---|
| omitted | `0.0.1`, stable |
| `''` | `0.0.1-preview` |
| `3` | `0.0.1-preview3` |
| `next` | `0.0.1-preview<N>`, one above the highest existing tag |

- `-Module` is Core by default. The tag is `<package>/v<version>`, such as `Quietly/v0.0.1-preview`.
- `-Tag` is an alias of `-Version`.
- Without `-Merge` the flow waits for a manual merge of its pull request.
- One confirmation covers the whole flow and names each lowered minimum. `-WhatIf` writes nothing and makes no network call.
- To continue an interrupted run, use the printed `Invoke-QuietRelease.ps1 -Resume` command.

## Dependencies and effects

The [Invoke-QuietRelease library](lib/Invoke-QuietRelease.md) translates the parameters. One commit on a `release/*` branch holds the version and the lowered minimums. The effects and the requirements are those of the flow. The pushed tags start the publication on PowerShell Gallery, where a version is never reusable.

## Findings

- The minimums in the confirmation come from the current checkout. The flow computes them again on the fetched `develop` before it commits, and the pull request lists that result.
- A minimum is only lowered, never raised. Each module raises its own with [Set-QuietCoreDependency.ps1](Set-QuietCoreDependency.md).

## Verdict

Use this command to release. Use `Invoke-QuietRelease.ps1` directly to resume a run, or for its remote, message and polling options.

<!-- script-contract:begin -->
## Execution contract

Purpose: Governs one release: sets the manifest version, lowers the minimums above it, then runs the release flow.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
