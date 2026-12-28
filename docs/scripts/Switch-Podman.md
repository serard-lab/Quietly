# Switch-Podman.ps1

<!-- script-source:begin -->
Source file: [`Switch-Podman.ps1`](../../scripts/Switch-Podman.ps1)
<!-- script-source:end -->

Makes an existing Podman machine the one every repository script uses for `podman`, by writing `machine: <name>` to
the checkout's `.container.local.yaml`, which Git ignores. It can start the machine and make it the default connection
of Podman itself. The scripts read the setting through
[ContainerConfiguration.psm1](lib/ContainerConfiguration.md) and refuse a stopped machine.

## Usage

```powershell
pwsh -NoProfile -File scripts/Switch-Podman.ps1 -Name serard-lab -WhatIf           # preview
pwsh -NoProfile -File scripts/Switch-Podman.ps1 -Name serard-lab -Start            # use it, started
pwsh -NoProfile -File scripts/Switch-Podman.ps1 -Name serard-lab -Default          # also Podman's default connection
```

| Parameter | Effect |
| --- | --- |
| `-Name` | machine name, required. Tab completes the existing machines |
| `-Start` | starts the machine when it is stopped |
| `-Default` | `podman system connection default <name>`, or `<name>-root` for a rootful machine |
| `-WorkspaceRoot` | checkout holding `.container.local.yaml`; defaults to this checkout |
| `-Podman` | Podman executable; defaults to `podman` on `PATH` |

`.container.local.yaml` is validated first: an invalid file fails with its `ContainerConfiguration*` code and is never
rewritten. A missing file is created with `schema: 1`; an existing top-level `machine:` line is replaced and every other
byte kept; otherwise the line is appended. The output is one row: `Name`, `Connection`, `Configuration` (the file),
`Outcome` (`Created`, `Updated`, `Unchanged`, or empty when the write was declined), `Running`, `Started` and
`Default`. A machine Podman does not list fails with `PodmanMachineMissing`. A `CONTAINER_CONNECTION` set in the
environment still wins over the file. To return to Podman's default connection, set `machine: ''` in the file.

## Dependencies

- PowerShell 7.6 or later.
- `podman` with a machine provider.
- [Podman.psm1](lib/Podman.md), which holds the logic, and [ContainerConfiguration.psm1](lib/ContainerConfiguration.md), which reads the configured machine.

## Side effects

- Creates or rewrites `.container.local.yaml`, UTF-8 without a BOM, after `ShouldProcess`.
- `-Start` runs `podman machine start <name>`; `-Default` changes the default connection of every `podman` client of this user.
- Each Tab on `-Name` runs `podman machine list`, with a 15 s deadline.

## Review and verdict

- The entry point stops on any error, forwards its parameters to `Invoke-QuietScriptSwitchPodman` and holds no logic.
- Every step, failure and preview is tested in [Podman.Tests.ps1](../../test/scripts/unit/lib/Podman.Tests.ps1) with doubles of `podman`; the file text is tested byte for byte in [ContainerConfiguration.Tests.ps1](../../test/scripts/unit/lib/ContainerConfiguration.Tests.ps1). The integration test runs the entry point without a real Podman: missing executable, with and without `-WhatIf`, writing nothing, and an invalid name.
- Gap: no automated test drives a real machine.

Verdict: fit for use on a workstation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Makes an existing Podman machine the one the scripts use, and can start it and make it Podman's default connection.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
