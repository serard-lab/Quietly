# New-PodmanMachine.ps1

<!-- script-source:begin -->
Source file: [`New-PodmanMachine.ps1`](../../scripts/New-PodmanMachine.ps1)
<!-- script-source:end -->

Creates a Podman machine on WSL, gives it the WSL configuration of `.wsl/`, and can make it the default Podman
connection. On an existing machine it only applies the configuration and the default. It never starts or stops the
machine: [Start-PodmanMachine.ps1](Start-PodmanMachine.md), [Stop-PodmanMachine.ps1](Stop-PodmanMachine.md) and
[Restart-PodmanMachine.ps1](Restart-PodmanMachine.md) do. The scripts use the machine that
[Switch-Podman.ps1](Switch-Podman.md) names in the container configuration
([ContainerConfiguration.psm1](lib/ContainerConfiguration.md)), and fail while it is stopped.

## Usage

```powershell
pwsh -NoProfile -File scripts/New-PodmanMachine.ps1 -WhatIf                             # preview podman-machine-default
pwsh -NoProfile -File scripts/New-PodmanMachine.ps1 -Name dev -Cpus 4 -MemoryMB 8192    # a second machine, stopped
pwsh -NoProfile -File scripts/New-PodmanMachine.ps1 -Name dev -Default                  # make it the default connection
pwsh -NoProfile -File scripts/New-PodmanMachine.ps1 -Name dev -WslTemplate podman-dev   # copy .wsl/podman-dev.wsl.conf
pwsh -NoProfile -File scripts/Switch-Podman.ps1 -Name dev -Start                        # then start it and use it
```

| Parameter | Effect |
| --- | --- |
| `-Name` | machine name; defaults to `podman-machine-default`. Tab completes the existing machines; a new name creates a machine |
| `-Cpus`, `-MemoryMB`, `-DiskSizeGB`, `-Rootful` | `podman machine init` options of a new machine; on an existing machine they fail with `PodmanMachineExists` |
| `-Default` | `podman system connection default <name>`, or `<name>-root` for a rootful machine |
| `-WslTemplate` | template `.wsl/<WslTemplate>.wsl.conf`, or `.wsl/local/<WslTemplate>.wsl.conf`, which replaces it; by default the one of the machine's distribution when it exists, otherwise `podman-machine-default` |
| `-WorkspaceRoot` | checkout that holds `.wsl/`; defaults to this checkout |
| `-Podman` | Podman executable; defaults to `podman` on `PATH` |

The WSL distribution of machine `<name>` is `<name>` when the name starts with `podman`, otherwise `podman-<name>`. A
second machine `dev` therefore lives in `podman-dev`. The template is copied whole to its `/etc/wsl.conf`, as
[Set-WslConfiguration.ps1](Set-WslConfiguration.md) does, so [Set-PodmanMachine.ps1](Set-PodmanMachine.md) `-Name dev`
reapplies it later when `.wsl/podman-dev.wsl.conf` exists.

The output is one row: `Name`, `Distribution`, `Machine` (`Created` or `Existing`), `Template`, `WslConfiguration`
(`Created`, `Updated` or `Unchanged`), `Connection`, `Default` and `Restart`. `Restart` names the commands that apply a
changed configuration to a running machine; `Restart-PodmanMachine.ps1 -Name <name>` runs them.

## Dependencies

- PowerShell 7.7 or later, on Windows.
- `podman` with a WSL machine provider, and `wsl.exe`.
- [Podman.psm1](lib/Podman.md), which holds all the logic, and [WslConfiguration.psm1](lib/WslConfiguration.md).

## Side effects

- `podman machine init` downloads the machine image and registers a WSL distribution.
- `/etc/wsl.conf` is replaced after a backup `/etc/wsl.conf.<UTC stamp>.bak`, unless it already holds the template.
- Reading the distribution of a stopped machine starts it. The script then terminates it, so that Podman starts it with its own services. This also happens under `-WhatIf` for an existing machine.
- The machine is never started, stopped or restarted. A changed configuration of a running machine reports the `Restart` command that applies it.
- `-Default` changes the default connection of every `podman` client of this user.

## Review and verdict

- The entry point forwards its parameters to `Invoke-QuietScriptNewPodmanMachine` and holds no logic.
- Every step, failure and preview is tested in [Podman.Tests.ps1](../../test/scripts/unit/lib/Podman.Tests.ps1) with doubles of `podman` and `wsl.exe`. The integration test runs the entry point without a real Podman: missing executable, invalid template and invalid name.
- Gap: no automated test creates a real machine. The distribution naming rule follows Podman's WSL provider and is checked after each creation (`PodmanMachineDistributionMissing`).
- Gap: declining the creation under `-WhatIf` previews nothing after it, because the later steps need the machine.

Verdict: fit for use on a Windows workstation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Creates a Podman machine on WSL with the WSL configuration of .wsl/, and can make it the default.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
