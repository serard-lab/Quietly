# New-WslTemplate.ps1

<!-- script-source:begin -->
Source file: [`New-WslTemplate.ps1`](../../scripts/New-WslTemplate.ps1)
<!-- script-source:end -->

Creates a WSL template that belongs to one workstation: `.wsl/local/<distribution>.wsl.conf`. Git ignores
`.wsl/local/`, so a personal distribution, such as the one that holds a personal Podman machine, gets its own
`/etc/wsl.conf` without putting its name in the repository.

The new template keeps the settings and comments of a shared template, `podman-machine-default` by default. Its
leading comment lines are replaced by a header that names the distribution and the source. A local template replaces
the shared template of the same name for [Set-WslConfiguration.ps1](Set-WslConfiguration.md),
[Set-PodmanMachine.ps1](Set-PodmanMachine.md) and [New-PodmanMachine.ps1](New-PodmanMachine.md).

## Usage

```powershell
pwsh -NoProfile -File scripts/New-WslTemplate.ps1 -Distribution podman-dev -WhatIf           # preview
pwsh -NoProfile -File scripts/New-WslTemplate.ps1 -Distribution podman-dev                   # create
pwsh -NoProfile -File scripts/New-WslTemplate.ps1 -Distribution podman-dev -From other -Force # replace from another template
pwsh -NoProfile -File scripts/Set-PodmanMachine.ps1 -Name dev                                 # then apply it
```

| Parameter | Effect |
| --- | --- |
| `-Distribution` | distribution the template configures, exactly as `wsl.exe --list` prints it: `podman-<machine>` for a Podman machine whose name does not start with `podman`. Tab completes the registered distributions. It need not be registered yet |
| `-From` | source template, local or shared; defaults to `podman-machine-default`. Tab completes the templates |
| `-Force` | replaces an existing local template after a backup; without it, an existing one fails with `WslTemplateExists` |
| `-WorkspaceRoot` | checkout that holds `.wsl/`; defaults to this checkout |

The output has one row: `Name`, `Path`, `Source` and `Outcome`, which is `Created` or `Replaced`. Edit the new file
to change the settings of that distribution, then apply it.

## Dependencies

- PowerShell 7.7 or later.
- [WslConfiguration.psm1](lib/WslConfiguration.md), which holds all the logic.
- `wsl.exe`, only for the Tab completion of `-Distribution`.

## Side effects

- Writes `.wsl/local/<distribution>.wsl.conf`, creating `.wsl/local/` when needed.
- With `-Force`, first copies an existing file to `<file>.<UTC stamp>.bak`.
- Nothing is applied to WSL. `-WhatIf` and `-Confirm` apply to the write.

## Review and verdict

- The entry point stops on any error, forwards its parameters to `Invoke-QuietScriptNewWslTemplate` and holds no logic; each completer is one call, to `Get-QuietWslRegisteredCompletion` or `Get-QuietWslDistributionCompletion`.
- Every behaviour, error and preview is tested in [WslConfiguration.Tests.ps1](../../test/scripts/unit/lib/WslConfiguration.Tests.ps1) and [New-WslTemplate.Tests.ps1](../../test/scripts/integration/entrypoints/New-WslTemplate.Tests.ps1). The completion of `-Distribution` calls the real `wsl.exe`; no test exercises it.
- The source is validated before anything is written. The new header holds only comments, so the new text is valid too.
- Only leading comment lines are replaced: a comment further down that names the source distribution is kept as it is.

Verdict: fit for use on a Windows workstation.

<!-- script-contract:begin -->
## Execution contract

Purpose: Creates .wsl/local/<distribution>.wsl.conf, a WSL template of this workstation that Git ignores, from another template.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
