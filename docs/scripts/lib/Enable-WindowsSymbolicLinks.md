# Enable-WindowsSymbolicLinks.psm1

<!-- script-source:begin -->
Source file: [`lib/Enable-WindowsSymbolicLinks.psm1`](../../../scripts/lib/Enable-WindowsSymbolicLinks.psm1)
<!-- script-source:end -->

Exports `Invoke-QuietScriptEnableWindowsSymbolicLinks` for
[Enable-WindowsSymbolicLinks.ps1](../Enable-WindowsSymbolicLinks.md). Importing the module changes nothing.

```powershell
Import-Module ./scripts/lib/Enable-WindowsSymbolicLinks.psm1 -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptEnableWindowsSymbolicLinks -WhatIf
```

## Review and verdict

The command reads `AllowDevelopmentWithoutDevLicense` under
`HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock`. When it is not `1`, the command starts the `reg.exe`
of the system directory through an elevation prompt, waits for it and reads the value again. `reg.exe` creates the key
when it is missing and keeps its other values.

It then creates a link in a new temporary directory, with the rights of the caller, and deletes the directory even
when Windows refuses the link. A refused link leaves Developer Mode on.

[Unit tests](../../../test/scripts/unit/lib/Enable-WindowsSymbolicLinks.Tests.ps1) verify the exact elevated command,
the value that is already set, the preview, a declined prompt, a failed or ineffective write and a refused link. They
use PowerShell doubles: they change no registry value and create no link.

<!-- script-contract:begin -->
## Execution contract

Purpose: Turns on Windows Developer Mode when it is off, then proves that this process can create a symbolic link.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
