# Enable-WindowsHibernation.ps1

<!-- script-source:begin -->
Source file: [`Enable-WindowsHibernation.ps1`](../../scripts/Enable-WindowsHibernation.ps1)
<!-- script-source:end -->

Enables Windows hibernation by running `powercfg.exe /hibernate on`.

```powershell
./scripts/Enable-WindowsHibernation.ps1 -WhatIf
./scripts/Enable-WindowsHibernation.ps1 -Confirm
```

Run from PowerShell 7.7 or later on Windows. The operation may require an elevated
PowerShell session. `-WhatIf` previews the change without invoking `powercfg.exe`.

## Review and verdict

The entry point delegates to [Enable-WindowsHibernation.psm1](lib/Enable-WindowsHibernation.md).
The helper checks the native exit code and reports a clear error if enabling hibernation fails.

<!-- script-contract:begin -->
## Execution contract

Purpose: Enables Windows hibernation.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
