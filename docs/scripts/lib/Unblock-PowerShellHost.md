# Unblock-PowerShellHost.psm1

<!-- script-source:begin -->
Source file: [`lib/Unblock-PowerShellHost.psm1`](../../../scripts/lib/Unblock-PowerShellHost.psm1)
<!-- script-source:end -->

Implements [Unblock-PowerShellHost.ps1](../Unblock-PowerShellHost.md). Exports only `Invoke-QuietScriptUnblockPowerShellHost`. Imported without name checking; import defines the commands without running the operation.

## Purpose and usage

Removes the downloaded-from-Internet mark (`Zone.Identifier` alternate data stream) from the files of one extracted PowerShell directory, so that PowerShell loads its own module format files again.

```powershell
Import-Module ./scripts/lib/Unblock-PowerShellHost.psm1 -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptUnblockPowerShellHost -Path "$HOME\Documents\PowerShell-7.7.1-win-x64" -WhatIf
```

The result names the `Directory`, the number of files `Scanned` and the number `Unblocked`.

| Function | Responsibility |
|---|---|
| `Invoke-QuietScriptUnblockPowerShellHost` | Exported wrapper: one ShouldProcess confirmation for the whole directory, then validation, scan, removal and verification |
| `Resolve-QuietPowerShellHostDirectory` | Full path of an existing real directory (not a link) with `pwsh.exe` or `pwsh` at its root |
| `Get-QuietMarkedHostFiles` | Recursive scan that includes hidden and system files and skips links, so the walk never leaves the directory |
| `Test-QuietDownloadMark` | Adapter: does the file carry a `Zone.Identifier` stream; always false outside Windows |
| `Clear-QuietDownloadMark` | Adapter: removes that stream with `-ErrorAction Stop`, without a second confirmation |

## Dependencies and effects

No module import and no network, process or registry access. Under `-WhatIf` the wrapper returns before reading the directory. Otherwise it removes only `Zone.Identifier` streams of files inside the validated directory; file contents, other streams, attributes, PATH and profiles are unchanged. After removal every previously marked file is checked again, and a remaining mark fails with `PowerShellHostUnblockIncomplete: <file>`. Errors: `PowerShellHostDirectoryMissing`, `PowerShellHostDirectoryIsLink`, `PowerShellHostExecutableMissing`.

Outside Windows no file carries the stream, so the operation reports zero unblocked files.

## Critical review and verdict

- The root check only requires a PowerShell executable name at the top of the directory; it does not authenticate the binaries. Removing the mark is a statement of trust in the archive, which the caller makes by running the script. A PowerShell installed by [Initialize-PowerShellHost.ps1](../Initialize-PowerShellHost.md) is checked against its locked SHA-256 instead and never needs this script.
- Links inside the directory are skipped rather than followed, and the directory itself may not be a link, so no file outside the given tree changes.
- The confirmation covers the whole directory once; files are not confirmed one by one.

[Unblock-PowerShellHost.Tests.ps1](../../../test/scripts/unit/lib/Unblock-PowerShellHost.Tests.ps1) covers the validation (relative paths, both executable names, missing directory, file, link, foreign executable), the scan (hidden files included, linked directory skipped), the wrapper with doubles (preview without scan, report, remaining mark, invalid directory) on every platform, and real `Zone.Identifier` streams on Windows (removal with content kept, preview keeping the mark). The module is mutated with a break of 100 %, on Linux and on Windows (`_windows` in `psmutant.config.json`); the two stream adapters are tested for real on Windows and replaced by doubles elsewhere, like the repository's HTTP adapters. A double that always finds a mark proves on every host that no stream is read off Windows.

Verdict: suitable for clearing a browser-extracted portable PowerShell; prefer Initialize-PowerShellHost.ps1 for a verified installation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Removes the downloaded-from-Internet mark (Zone.Identifier) from every file of one extracted PowerShell directory.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
