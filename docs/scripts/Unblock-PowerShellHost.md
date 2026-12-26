# Unblock-PowerShellHost.ps1

<!-- script-source:begin -->
Source file: [`Unblock-PowerShellHost.ps1`](../../scripts/Unblock-PowerShellHost.ps1)
<!-- script-source:end -->

## Purpose and usage

Removes the downloaded-from-Internet mark (the `Zone.Identifier` stream) from every file of one extracted PowerShell directory. Windows Explorer copies that mark from a browser-downloaded ZIP onto each extracted file; PowerShell then refuses the format files of its own PSResourceGet and PowerShellGet modules.

```powershell
pwsh -NoProfile -File ./scripts/Unblock-PowerShellHost.ps1 -Path "$HOME\Documents\PowerShell-7.7.1-win-x64" -WhatIf
pwsh -NoProfile -File ./scripts/Unblock-PowerShellHost.ps1 -Path "$HOME\Documents\PowerShell-7.7.1-win-x64"
```

A PowerShell extracted by [Initialize-PowerShellHost.ps1](Initialize-PowerShellHost.md) never carries the mark: it is downloaded with HttpClient and extracted with .NET, which write no `Zone.Identifier` stream.

This entry point forwards its bound parameters, including the standard preview options, to [Unblock-PowerShellHost.psm1](lib/Unblock-PowerShellHost.md). See that library for the validation, effects and review.

## Dependencies and effects

Imports its local library with `-DisableNameChecking -ErrorAction Stop` and invokes `Invoke-QuietScriptUnblockPowerShellHost`. Import alone does not run the operation. The only change is the removal of `Zone.Identifier` streams inside the given directory; no file content, PATH, profile or setting changes.

<!-- script-contract:begin -->
## Execution contract

Purpose: Removes the downloaded-from-Internet mark (Zone.Identifier) from every file of one extracted PowerShell directory.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
