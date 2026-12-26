# Enable-WindowsSymbolicLinks.ps1

<!-- script-source:begin -->
Source file: [`Enable-WindowsSymbolicLinks.ps1`](../../scripts/Enable-WindowsSymbolicLinks.ps1)
<!-- script-source:end -->

Lets a process without administrator rights create symbolic links. It turns on Windows Developer Mode, the machine-wide
DWORD `AllowDevelopmentWithoutDevLicense` set to `1`, then creates and deletes a real link to prove the result.

Three engine cases need it on a Windows workstation: the ones that check that Recall refuses a linked archive, journal
or store.

```powershell
pwsh -NoProfile -File scripts/Enable-WindowsSymbolicLinks.ps1 -WhatIf   # preview
pwsh -NoProfile -File scripts/Enable-WindowsSymbolicLinks.ps1           # accept the Windows elevation prompt
```

Use PowerShell 7.7 or later on Windows, in an ordinary session. Only the registry write is elevated. A run where
Developer Mode is already on asks for nothing. New links work at once, with no sign-out.

The result holds `Changed`, which tells whether the value was written, and `SymbolicLinks`.

| Error | Meaning |
| --- | --- |
| `DeveloperModeNotEnabled` | the prompt was declined, `reg.exe` failed or the value did not change |
| `SymbolicLinkRefused` | the value is `1` but Windows still refuses a link, for example because of a policy |

## Review and verdict

The entry point delegates to [Enable-WindowsSymbolicLinks.psm1](lib/Enable-WindowsSymbolicLinks.md).

- **Wider than links**: Developer Mode applies to every user of the machine and also allows the installation of apps
  from outside the Store. Turn it off in the Windows settings, under the developer options.
- **Elevated session**: an administrator process can create links without Developer Mode, so there the final check
  proves nothing. Run the script from an ordinary session.
- **Never implicit on a workstation**: no other script calls it. In the CI, every Windows job runs it with
  `-Confirm:$false` right after it prepares its PowerShell host. A hosted runner is an administrator, so there the
  elevation shows no prompt and the final check proves only that links work.

The [entry-point tests](../../test/scripts/integration/entrypoints/WindowsSettings.Tests.ps1) exercise the preview in a
child PowerShell process where the registry read, the elevation and the link creation are blocked.

<!-- script-contract:begin -->
## Execution contract

Purpose: Lets a process without administrator rights create symbolic links, by turning on Windows Developer Mode.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
