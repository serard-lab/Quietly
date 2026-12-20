# Set-PodmanMachine.ps1

<!-- script-source:begin -->
Source file: [`Set-PodmanMachine.ps1`](../../scripts/Set-PodmanMachine.ps1)
<!-- script-source:end -->

Applies the WSL configuration of `.wsl/` to an existing Podman machine and can make it the default Podman connection.
It is the Podman side of [Set-WslConfiguration.ps1](Set-WslConfiguration.md): it takes a machine name, finds the WSL
distribution that holds it, and applies that distribution's template with the same function and the same rules.
[New-PodmanMachine.ps1](New-PodmanMachine.md) creates a machine; [Restart-PodmanMachine.ps1](Restart-PodmanMachine.md) applies a change to a running one.

## Usage

```powershell
pwsh -NoProfile -File scripts/Set-PodmanMachine.ps1 -Name serard-lab -WhatIf    # preview
pwsh -NoProfile -File scripts/Set-PodmanMachine.ps1 -Name serard-lab -Default   # apply, then make it the default connection
pwsh -NoProfile -File scripts/Set-PodmanMachine.ps1                             # podman-machine-default
```

| Parameter | Effect |
| --- | --- |
| `-Name` | machine name, as `podman machine list` prints it; defaults to `podman-machine-default`. Tab completes the existing machines |
| `-Default` | `podman system connection default <name>`, or `<name>-root` for a rootful machine |
| `-WorkspaceRoot` | checkout that holds `.wsl/`; defaults to this checkout |
| `-Podman` | Podman executable; defaults to `podman` on `PATH` |

The distribution of machine `<name>` is `<name>` when the name starts with `podman`, otherwise `podman-<name>`:
`dev` lives in `podman-dev` and takes `.wsl/podman-dev.wsl.conf`, or `.wsl/local/podman-dev.wsl.conf`, which replaces
it. The template must exist (`WslTemplateMissing`); there is no fallback to another template. A machine of one
workstation gets its own template in `.wsl/local/`, which Git ignores, from
[New-WslTemplate.ps1](New-WslTemplate.md): `-Distribution podman-dev`.

The output has the rows of `Set-WslConfiguration.ps1`: `Kind`, `Name`, `Target`, `Outcome` and `Restart`. For a
running machine, `Restart` is `podman machine stop <name>; podman machine start <name>`. A stopped machine applies the
change at its next start. `-Default` adds a row of `Kind` `Connection` and `Outcome` `Default`. The script never
restarts the machine: `Restart-PodmanMachine.ps1 -Name <name>` does.

## Dependencies

- PowerShell 7.7 or later.
- `podman` with a WSL machine provider, and `wsl.exe`.
- [Podman.psm1](lib/Podman.md), which holds the logic, and [WslConfiguration.psm1](lib/WslConfiguration.md), which applies the template.

## Side effects

- `/etc/wsl.conf` of the distribution is replaced after a backup `/etc/wsl.conf.<UTC stamp>.bak`, unless it already holds the template.
- Reading the distribution starts it, including under `-WhatIf`. When the machine was stopped, the distribution is terminated again afterwards, even on failure, so that Podman starts it with its own services.
- `-Default` changes the default Podman connection.
- `-WhatIf` and `-Confirm` apply to each change.
- Each Tab on `-Name` runs `podman machine list`, with a 15 s deadline.

## Review and verdict

- The entry point stops on any error, forwards its parameters to `Invoke-QuietScriptSetPodmanMachine` and holds no logic.
- Every step, failure and preview is tested in [Podman.Tests.ps1](../../test/scripts/unit/lib/Podman.Tests.ps1) with doubles. The integration test runs the entry point without a real Podman: missing executable, with and without `-WhatIf`, and an invalid name.
- The configuration goes through `Invoke-QuietScriptSetWslConfiguration`, so the WSL rules are not duplicated.

Verdict: fit for use on a Windows workstation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Applies the WSL configuration of .wsl/ to an existing Podman machine and can make it the default connection.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
