# Set-WslConfiguration.ps1

<!-- script-source:begin -->
Source file: [`Set-WslConfiguration.ps1`](../../scripts/Set-WslConfiguration.ps1)
<!-- script-source:end -->

Applies the WSL templates of the checkout's `.wsl/` directory:

| Template | Target |
| --- | --- |
| `.wsl/wsl.conf.tpl` | `%UserProfile%\.wslconfig`, the Windows WSL 2 configuration shared by every distribution |
| `.wsl/<distribution>.wsl.conf` | `/etc/wsl.conf` inside the distribution named `<distribution>`, written as root |

`.wsl/local/`, ignored by Git, holds the templates of one workstation in the same layout, such as the distribution of
a personal Podman machine. A local template replaces the shared template of the same name.
[New-WslTemplate.ps1](New-WslTemplate.md) creates one from a shared template.

A template is copied whole, comments included, with LF line endings: it replaces every line of the target. Nothing is
merged, because WSL applies its own default to every key a template does not set. A setting that another tool wrote,
such as the `[user] default=user` that Podman sets in its machine, must therefore be in the template, or it is lost.
Each template is validated before anything is read or written.

## Usage

```powershell
pwsh -NoProfile -File scripts/Set-WslConfiguration.ps1 -WhatIf                     # preview every template
pwsh -NoProfile -File scripts/Set-WslConfiguration.ps1                             # apply every template
pwsh -NoProfile -File scripts/Set-WslConfiguration.ps1 -Scope Windows              # only .wslconfig
pwsh -NoProfile -File scripts/Set-WslConfiguration.ps1 -Scope Distributions -Distribution podman-machine-default
```

| Parameter | Effect |
| --- | --- |
| `-Scope` | `All` (default), `Windows` or `Distributions`; case-sensitive |
| `-Distribution` | only these distributions; each needs its template and must be registered, otherwise the run fails. Tab completes the names of the `.wsl/<distribution>.wsl.conf` templates, of `-WorkspaceRoot` when given |
| `-UserProfile` | folder that holds `.wslconfig`; defaults to the user profile |
| `-WorkspaceRoot` | checkout that holds `.wsl/`; defaults to this checkout |

The output has one row per template: `Kind`, `Name`, `Target`, `Outcome` and `Restart`.

- `Outcome` is `Created`, `Updated`, `Unchanged` or `Missing`. `Missing` means the distribution has a template but is not registered on this machine.
- `Restart` is the command that applies the change: `wsl.exe --shutdown` for `.wslconfig`, `wsl.exe --terminate <distribution>` for a distribution.
- The script never restarts WSL itself.

To configure another distribution, add `.wsl/<name>.wsl.conf`, or `.wsl/local/<name>.wsl.conf` for this workstation
only, where `<name>` is exactly what `wsl.exe --list` prints: a Podman machine `dev` lives in `podman-dev`, so
`-Distribution dev` fails with `WslDistributionMissing`.
For a Podman machine, [Set-PodmanMachine.ps1](Set-PodmanMachine.md) takes the machine name instead and applies the same rules.

## Dependencies

- PowerShell 7.7 or later.
- `wsl.exe`, for distribution targets only.
- [WslConfiguration.psm1](lib/WslConfiguration.md), which holds all the logic.

## Side effects

- Before a changed file is written, a copy is kept as `<file>.<UTC stamp>.bak` next to it, in Windows or in the distribution.
- A file that would not change is not written.
- Reading a distribution starts it if it is stopped, including under `-WhatIf`.
- `-WhatIf` and `-Confirm` apply per target.

## Review and verdict

- The entry point stops on any error, forwards its parameters to `Invoke-QuietScriptSetWslConfiguration` and holds no logic; its completer is one call, to `Get-QuietWslDistributionCompletion`.
- Every behaviour, error and preview is tested in [WslConfiguration.Tests.ps1](../../test/scripts/unit/lib/WslConfiguration.Tests.ps1). The real `wsl.exe` path was checked by hand against `podman-machine-default`; no test exercises it.
- Every target is written with LF line endings. A CRLF `.wslconfig` is therefore rewritten once, even when its settings already match.

Verdict: fit for use on a Windows workstation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Copies .wsl/wsl.conf.tpl to the Windows .wslconfig and .wsl/<distribution>.wsl.conf to /etc/wsl.conf of each distribution.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
