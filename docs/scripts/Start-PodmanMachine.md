# Start-PodmanMachine.ps1

<!-- script-source:begin -->
Source file: [`Start-PodmanMachine.ps1`](../../scripts/Start-PodmanMachine.ps1)
<!-- script-source:end -->

Starts an existing Podman machine when it is stopped. Without `-Name` it starts the machine the scripts use, named by
[Switch-Podman.ps1](Switch-Podman.md) in the container configuration. [Stop-PodmanMachine.ps1](Stop-PodmanMachine.md)
and [Restart-PodmanMachine.ps1](Restart-PodmanMachine.md) are its counterparts; [New-PodmanMachine.ps1](New-PodmanMachine.md)
creates a machine.

## Usage

```powershell
pwsh -NoProfile -File scripts/Start-PodmanMachine.ps1 -WhatIf          # preview, configured machine
pwsh -NoProfile -File scripts/Start-PodmanMachine.ps1 -Name serard-lab
```

| Parameter | Effect |
| --- | --- |
| `-Name` | machine name; defaults to `machine` of `.container.yaml` and `.container.local.yaml`, else `podman-machine-default`. Tab completes the existing machines |
| `-WorkspaceRoot` | checkout holding the container configuration; defaults to this checkout |
| `-Podman` | Podman executable; defaults to `podman` on `PATH` |

The output is one row: `Name`, `Connection` (`<name>`, or `<name>-root` for a rootful machine), `Outcome` (`Started`, or `Unchanged` for a running machine) and
`Running`. A machine Podman does not list fails with `PodmanMachineMissing`; a failed step with
`PodmanMachineStartFailed` or `PodmanMachineStopFailed`. A change declined by `-WhatIf` or `-Confirm` returns no row.

## Dependencies

- PowerShell 7.7 or later.
- `podman` with a machine provider.
- [Podman.psm1](lib/Podman.md), which holds the logic, and [ContainerConfiguration.psm1](lib/ContainerConfiguration.md), which reads the configured machine.

## Side effects

- `podman machine start <name>`, after `ShouldProcess`, which also starts the machine's WSL distribution.
- Each Tab on `-Name` runs `podman machine list`, with a 15 s deadline.

## Review and verdict

- The entry point stops on any error, forwards its parameters to `Invoke-QuietScriptStartPodmanMachine` and holds no logic.
- Every outcome, failure and preview is tested in [Podman.Tests.ps1](../../test/scripts/unit/lib/Podman.Tests.ps1) with doubles of `podman`. The integration test runs the entry point without a real Podman: missing executable, with and without `-WhatIf`, and an invalid name.
- Gap: no automated test drives a real machine.

Verdict: fit for use on a workstation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Starts an existing Podman machine when it is stopped.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
