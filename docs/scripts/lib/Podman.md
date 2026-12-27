# Podman.psm1

<!-- script-source:begin -->
Source file: [`lib/Podman.psm1`](../../../scripts/lib/Podman.psm1)
<!-- script-source:end -->

Library of the Podman scripts: [New-PodmanMachine.ps1](../New-PodmanMachine.md) and
[Set-PodmanMachine.ps1](../Set-PodmanMachine.md) create a machine on WSL and copy its WSL template;
[Start-PodmanMachine.ps1](../Start-PodmanMachine.md), [Stop-PodmanMachine.ps1](../Stop-PodmanMachine.md) and
[Restart-PodmanMachine.ps1](../Restart-PodmanMachine.md) drive its lifecycle; [Switch-Podman.ps1](../Switch-Podman.md)
chooses the machine the scripts use. Importing it changes nothing.
[ContainerConfiguration.psm1](ContainerConfiguration.md) reads `Get-QuietPodmanMachine` to point the scripts at the
configured machine.

`Invoke-QuietPodmanMachinePlan` checks every step before starting the first one. Only the exact `start` and `stop` operations are valid. A different spelling raises `PodmanMachineStepInvalid` before any machine changes. Distribution names, template kinds and configuration text are also case-sensitive.

```powershell
Import-Module ./scripts/lib/Podman.psm1 -DisableNameChecking -ErrorAction Stop
Get-QuietPodmanMachineName -Podman podman              # podman-machine-default, dev
Get-QuietPodmanMachine -Podman podman -Name podman-machine-default
Invoke-QuietScriptNewPodmanMachine -Name dev -Default -WhatIf
Invoke-QuietScriptRestartPodmanMachine -WhatIf          # the configured machine
Invoke-QuietScriptSwitchPodman -Name serard-lab -Start -WhatIf
```

## Functions

| Function | Role |
| --- | --- |
| `Get-QuietPodmanWslDistributionName` | The WSL distribution of a machine: its name, prefixed with `podman-` unless it starts with `podman`. |
| `Invoke-QuietPodmanCommand` | Runs `podman` with an exact argument vector; returns its output lines and its first error line. |
| `Get-QuietPodmanMachineName` | The machine names that `podman machine list` prints, in its order. |
| `Get-QuietPodmanMachineCompletion` | The machines that start with the typed word, ignoring case: the Tab completion of `-Name`. `-Argument` is the `$PSBoundParameters` of the completer block; a `-Podman` typed on the command line replaces `podman`. Nothing when Podman is missing or fails. |
| `Get-QuietPodmanMachine` | `{Name, Running, Rootful}` from `podman machine list` and `podman machine inspect`, or `$null`. |
| `Invoke-QuietPodmanStep` | Runs a changing `podman` command and raises its error code on failure. |
| `Invoke-QuietScriptNewPodmanMachine` | Orchestration of New-PodmanMachine.ps1, with one `ShouldProcess` per change. It never starts or stops the machine. |
| `Invoke-QuietScriptSetPodmanMachine` | Orchestration of Set-PodmanMachine.ps1: `Invoke-QuietScriptSetWslConfiguration` on the machine's distribution, then the default connection. |
| `Resolve-QuietPodmanMachineName` | The machine to act on: the name given, else `machine` of the container configuration, else `podman-machine-default`. |
| `Get-QuietPodmanMachineLifecyclePlan` | Plans a start, stop or restart of an existing machine without changing it: `{Name, Connection, Running, Steps, Outcome, Operation}`, `Steps` empty and `Outcome` `Unchanged` when the machine is already in the asked state, otherwise `Started`, `Stopped` or `Restarted`. |
| `Invoke-QuietPodmanMachinePlan` | Runs the steps of a plan in order; a failed stop skips the start. The caller decides with `ShouldProcess` first. |
| `Invoke-QuietScriptStartPodmanMachine`, `Invoke-QuietScriptStopPodmanMachine`, `Invoke-QuietScriptRestartPodmanMachine` | Orchestrations of the three lifecycle scripts: the plan, one `ShouldProcess` for its `Operation` (a restart included), then its run; `{Name, Connection, Outcome, Running}`. |
| `Invoke-QuietScriptSwitchPodman` | Orchestration of Switch-Podman.ps1: checks the machine, starts it on request, writes `machine: <name>` to `.container.local.yaml` with `Format-QuietContainerMachineText`, and sets the default connection on request. |

Error codes:

- `PodmanUnavailable`, `PodmanMachineListFailed`, `PodmanMachineInspectFailed`: Podman cannot be queried.
- `PodmanMachineMissing`: a script other than New-PodmanMachine.ps1 names a machine that Podman does not list.
- `PodmanMachineExists`: a sizing parameter was given for an existing machine.
- `PodmanMachineInitFailed`, `PodmanMachineDistributionMissing`, `PodmanMachineStartFailed`, `PodmanMachineStopFailed`, `PodmanConnectionDefaultFailed`: a step failed.
- `WslTemplateMissing`, `WslTemplateInvalid` and the `WslDistribution*` codes come from [WslConfiguration.psm1](WslConfiguration.md); the `ContainerConfiguration*` codes come from [ContainerConfiguration.psm1](ContainerConfiguration.md).

## Dependencies

- [Ci.Process.psm1](Ci.Process.md): `Invoke-CiProcess` runs `podman` with a deadline: 120 s for a query, 15 s for the list of a completion, 600 s for a start or a stop, 3600 s for `machine init`.
- [WslConfiguration.psm1](WslConfiguration.md): template text, distribution list, read, write and termination, and `Invoke-QuietScriptSetWslConfiguration` for Set-PodmanMachine.ps1.
- [ContainerConfiguration.psm1](ContainerConfiguration.md): the configured machine, the validation of `.container.local.yaml` and the text that names a machine in it.

## Side effects

- Creates a machine, starts, stops or restarts it, and changes the default Podman connection, each after `ShouldProcess` (one for a restart).
- Writes `/etc/wsl.conf` and its backup in the machine's distribution.
- Terminates the distribution of a machine that was not running, after reading it.
- Switch-Podman.ps1 creates or rewrites `.container.local.yaml`, UTF-8 without a BOM, after `ShouldProcess`.

## Critical findings review

- The distribution name rule ([Podman.psm1:17](../../../scripts/lib/Podman.psm1#L17)) mirrors Podman's WSL provider. It is not read from Podman, so a creation checks that the distribution is registered.
- `Get-QuietPodmanMachineCompletion` runs `podman machine list` on each Tab and swallows every failure, so completion never breaks.
- Preference variables do not cross module boundaries: `Invoke-QuietScriptSetPodmanMachine` passes `-WhatIf` and `-Confirm` on to `Invoke-QuietScriptSetWslConfiguration` explicitly, and each lifecycle orchestration holds its own guard, so that the `ScriptShouldProcess` check sees it.
- A machine is found by its exact name ([:94](../../../scripts/lib/Podman.psm1#L94)). Podman itself may treat names in another case as equal.
- Switch-Podman.ps1 validates `.container.local.yaml` before calling Podman ([:462](../../../scripts/lib/Podman.psm1#L462)), so an invalid file is never rewritten. It does not re-read the file it wrote; the text is valid by construction for a plain `machine:` line.
- Under `-WhatIf`, reading an existing stopped machine starts its distribution, then terminates it.
- The orchestration is tested with doubles only; no automated test drives a real Podman.

## Verdict

Sound for a workstation tool. Every change is previewable, an existing machine is never resized, it is started,
stopped or restarted only by the lifecycle scripts, and the WSL configuration follows the same copy rules as
`Set-WslConfiguration.ps1`.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the WSL distribution that holds a Podman machine: the machine name, prefixed with 'podman-' unless it already starts with 'podman'.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 6.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
