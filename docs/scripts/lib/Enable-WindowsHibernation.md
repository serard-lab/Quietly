# Enable-WindowsHibernation.psm1

<!-- script-source:begin -->
Source file: [`lib/Enable-WindowsHibernation.psm1`](../../../scripts/lib/Enable-WindowsHibernation.psm1)
<!-- script-source:end -->

Exports `Invoke-QuietScriptEnableWindowsHibernation` for
[Enable-WindowsHibernation.ps1](../Enable-WindowsHibernation.md). Importing the module
does not change power settings.

```powershell
Import-Module ./scripts/lib/Enable-WindowsHibernation.psm1 -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptEnableWindowsHibernation -WhatIf
```

## Review and verdict

The guarded operation evaluates `ShouldProcess` before checking the host, so `-WhatIf` can
preview on any platform. An approved execution requires Windows, invokes
`powercfg.exe /hibernate on`, and throws if the command exits unsuccessfully.

<!-- script-contract:begin -->
## Execution contract

Purpose: Enables hibernation with the Windows power configuration utility.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
