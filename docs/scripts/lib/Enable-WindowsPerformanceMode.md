# Enable-WindowsPerformanceMode.psm1

<!-- script-source:begin -->
Source file: [`lib/Enable-WindowsPerformanceMode.psm1`](../../../scripts/lib/Enable-WindowsPerformanceMode.psm1)
<!-- script-source:end -->

Exports `Invoke-QuietScriptEnableWindowsPerformanceMode` for
[Enable-WindowsPerformanceMode.ps1](../Enable-WindowsPerformanceMode.md). Importing this module
does not change power settings.

```powershell
Import-Module ./scripts/lib/Enable-WindowsPerformanceMode.psm1 -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptEnableWindowsPerformanceMode -WhatIf
```

## Review and verdict

The guarded operation evaluates `ShouldProcess` before checking the host, so `-WhatIf` can
preview on any platform. An approved execution requires Windows, invokes
`powercfg.exe /setactive SCHEME_MIN`, and throws for a nonzero exit code.

<!-- script-contract:begin -->
## Execution contract

Purpose: Activates the Windows High performance power plan.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
