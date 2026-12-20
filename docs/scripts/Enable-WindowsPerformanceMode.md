# Enable-WindowsPerformanceMode.ps1

<!-- script-source:begin -->
Source file: [`Enable-WindowsPerformanceMode.ps1`](../../scripts/Enable-WindowsPerformanceMode.ps1)
<!-- script-source:end -->

Activates the Windows **High performance** power plan with `powercfg.exe /setactive SCHEME_MIN`.

```powershell
./scripts/Enable-WindowsPerformanceMode.ps1 -WhatIf
./scripts/Enable-WindowsPerformanceMode.ps1 -Confirm
```

Run from PowerShell 7.7 or later on Windows. The operation changes the active system power
plan. `-WhatIf` previews the change without invoking `powercfg.exe`.

## Review and verdict

The entry point delegates to [Enable-WindowsPerformanceMode.psm1](lib/Enable-WindowsPerformanceMode.md).
The helper checks the native exit code and reports a clear error if activating the plan fails.

<!-- script-contract:begin -->
## Execution contract

Purpose: Activates the Windows High performance power plan.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
