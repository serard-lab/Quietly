# WslConfiguration.psm1

<!-- script-source:begin -->
Source file: [`lib/WslConfiguration.psm1`](../../../scripts/lib/WslConfiguration.psm1)
<!-- script-source:end -->

Library of [Set-WslConfiguration.ps1](../Set-WslConfiguration.md). It copies the WSL templates of `.wsl/` whole to the
Windows `.wslconfig` and to `/etc/wsl.conf` of each distribution. Importing it changes nothing.

```powershell
Import-Module ./scripts/lib/WslConfiguration.psm1 -DisableNameChecking -ErrorAction Stop
Get-QuietWslTemplateText -Path ./.wsl/podman-machine-default.wsl.conf
Invoke-QuietScriptSetWslConfiguration -Scope Windows -WhatIf
```

## Functions

| Function | Role |
| --- | --- |
| `ConvertFrom-QuietWslIni` | Strict template reader: blank lines, `#` or `;` comments, `[section]` and `key=value` inside a section. Any other line, a key outside a section or a duplicate key fails with `WslTemplateInvalid: <name>: line <n>`. |
| `Get-QuietWslTemplateText` | Validates a template and returns the text written to its target: the whole template, comments included, in LF, with a final LF. |
| `Get-QuietWslTemplate` | Lists `.wsl/wsl.conf.tpl` (`Windows`), then each `.wsl/<distribution>.wsl.conf` in ordinal order. A template of `.wsl/local/`, ignored by Git, replaces the shared one of the same name; `Local` tells which one is listed. |
| `ConvertTo-QuietWslLocalTemplateText` | The text of a local template made from another one: a header that names the distribution and the source, then the source without its leading comment lines, in LF. The header holds only comments, so a valid source gives a valid template. |
| `Invoke-QuietScriptNewWslTemplate` | Orchestration of [New-WslTemplate.ps1](../New-WslTemplate.md): writes `.wsl/local/<distribution>.wsl.conf` from `-From`, with one `ShouldProcess`. An existing one fails with `WslTemplateExists` unless `-Force`, which backs it up first. |
| `Get-QuietWslDistributionCompletion` | The distributions that have a template and start with the typed word, ignoring case: the Tab completion of `Set-WslConfiguration.ps1 -Distribution` and `New-WslTemplate.ps1 -From`. `-Argument` is the `$PSBoundParameters` of the completer block; a `-WorkspaceRoot` typed on the command line replaces the default checkout. |
| `Get-QuietWslDistribution` | Names the registered distributions (`wsl.exe --list --quiet`). |
| `Get-QuietWslRegisteredCompletion` | The registered distributions that start with the typed word, ignoring case; nothing when `wsl.exe` fails. `-Argument` is the `$PSBoundParameters` of the completer block. |
| `Stop-QuietWslDistribution` | Terminates a distribution (`wsl.exe --terminate`); used by [Podman.psm1](Podman.md), which also calls `Invoke-QuietScriptSetWslConfiguration` for [Set-PodmanMachine.ps1](../Set-PodmanMachine.md). |
| `Read-QuietWslDistributionFile` | Reads a file as root through `wsl.exe --exec sh`; `$null` when it is missing. |
| `Write-QuietWslDistributionFile` | Backs up the file, writes stdin to a sibling and renames it over the target. |
| `Invoke-QuietScriptSetWslConfiguration` | Orchestration, with one `ShouldProcess` per changed target. |

Error codes:

- `WslTemplateDirectoryMissing`, `WslTemplateNameInvalid`, `WslTemplateInvalid`, `WslTemplateMissing`, `WslTemplateExists`: a problem with the templates.
- `WslDistributionMissing`, `WslListFailed`, `WslDistributionReadFailed`, `WslDistributionWriteFailed`, `WslDistributionStopFailed`: a problem with a distribution.
- `WslUnavailable`: `wsl.exe` was not found.

## Dependencies

- [Ci.Process.psm1](Ci.Process.md): `Invoke-CiProcess` runs `wsl.exe` with an exact argument vector, a 300 s deadline and bounded stdin.
- `wsl.exe` on Windows, for distribution targets only.

## Side effects

- Writes `.wslconfig` and its backup.
- Writes `.wsl/local/<distribution>.wsl.conf` and, with `-Force`, its backup.
- Writes `/etc/wsl.conf`, its backup and a transient `/etc/wsl.conf.quiet-new` in a distribution.
- Sets `WSL_UTF8=1` for the duration of each `wsl.exe` call, then restores the previous value.

## Critical findings review

- Nothing is merged ([WslConfiguration.psm1:394](../../../scripts/lib/WslConfiguration.psm1#L394)): a template replaces its whole target, so a key that another tool wrote is lost unless the template sets it. This is deliberate: WSL applies its own default to every key a template does not set.
- Every target is written in LF ([:51](../../../scripts/lib/WslConfiguration.psm1#L51)). A CRLF `.wslconfig` is rewritten once, even when its settings already match.
- The backup is named to the second ([:397](../../../scripts/lib/WslConfiguration.psm1#L397)). An existing backup is never replaced: `Write-QuietWslDistributionFile` and `Write-QuietWslWindowsFile` fail instead. Two changes within the same second therefore fail the second one.
- `wsl.exe` writes its own messages in UTF-16. `WSL_UTF8` and dropping NUL characters ([:205](../../../scripts/lib/WslConfiguration.psm1#L205)) keep them readable.
- Reading a distribution starts it, even under `-WhatIf`.
- The real `wsl.exe` path is not covered by automated tests. Unit tests replace `Invoke-CiProcess`; reads and writes were checked by hand on `podman-machine-default`, on a file under `/tmp`.

## Verdict

Sound for a workstation tool. The template is the single source of each target, every write keeps a backup, and
nothing is written when the file would not change.

<!-- script-contract:begin -->
## Execution contract

Purpose: Reads a WSL configuration template into its ordered settings, {Section, Key, Value}, and rejects anything else.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
