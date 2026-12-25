---
kind: scope
scopes: .editorconfig, .gitattributes, .vscode/**, .wsl/**, scripts/Initialize-Workspace.ps1, scripts/Install-DevelopmentWorkstation.ps1, scripts/Set-WslConfiguration.ps1, scripts/New-WslTemplate.ps1, scripts/*-PodmanMachine.ps1, scripts/Switch-Podman.ps1, scripts/Remove-DuplicateClaudeProjects.ps1, scripts/Enable-WindowsSymbolicLinks.ps1
facets: dependencies, platforms
---
# Workstation, editor and daily loop

Guides: [first setup](../docs/README-first-setup.md), [development workstation](../docs/README-development-workstation.md), [editor extensions](../docs/README-development-editor-extensions.md).

## Daily loop

```powershell
pwsh -NoProfile -File scripts/Initialize-Workspace.ps1
pwsh -NoProfile -File scripts/Build-Workspace.ps1
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Git    # visible monitor; -Suite All for every companion
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1            # the gates a commit runs
```

- `Initialize-Workspace.ps1` verifies the monorepo structure and optionally restores Core's pinned resources.
- Rebuild before a run when binaries are missing or stale, and use a fresh process: a session may hold old assemblies.

## Setup scripts

| Script | Does | Never |
| --- | --- | --- |
| `Install-DevelopmentWorkstation.ps1` | installs and checks a complete workstation for the detected host | runs without an explicit request |
| `Initialize-PowerShellHost.ps1` | extracts a checksum-pinned PowerShell archive | installs it or changes a profile |
| `Initialize-TestTools.ps1` | prepares the pinned Pester, PSScriptAnalyzer and PSMutant in an isolated cache | installs a global module |
| `Initialize-Profilers.ps1` | downloads checksum-pinned diagnostic tools to an isolated cache | installs them globally |
| `Install-DotNet.ps1` | installs the pinned SDK in its own version directory | repairs or deletes an existing version implicitly |
| `Sync-DevelopmentEditorExtensions.ps1` | exports or installs the editor extension inventory | runs as a side effect of another script |
| `Set-WslConfiguration.ps1` | copies `.wsl/wsl.conf.tpl` to `.wslconfig` and `.wsl/<distribution>.wsl.conf` to that distribution's `/etc/wsl.conf`, whole, after a backup | merges a template into the existing file, or restarts WSL |
| `New-WslTemplate.ps1` | creates `.wsl/local/<distribution>.wsl.conf`, ignored by Git, from a shared template; a local template replaces the shared one of the same name | applies it to WSL, or commits a personal machine name |
| `Set-PodmanMachine.ps1` | applies `.wsl/<distribution>.wsl.conf` to an existing Podman machine through `Set-WslConfiguration`; on request makes it the default connection (`-Default`) | creates, starts or restarts the machine |
| `New-PodmanMachine.ps1` | creates a Podman machine with its `.wsl/` template; on request makes it the default connection (`-Default`) | resizes, starts or restarts a machine |
| `Start-`, `Stop-`, `Restart-PodmanMachine.ps1` | start, stop or restart an existing machine, by default the configured one | create or reconfigure a machine |
| `Switch-Podman.ps1` | writes `machine: <name>` to `.container.local.yaml`; on request starts it (`-Start`) or makes it the default connection (`-Default`) | edits the shared `.container.yaml` |
| `Remove-DuplicateClaudeProjects.ps1` | removes the projects that `.claude.json` lists under both `c:/` and `C:/`, after a backup; `-Undo` restores it | writes while a `claude` process runs, or merges two entries that differ |
| `Enable-WindowsSymbolicLinks.ps1` | turns on Windows Developer Mode through an elevation prompt, then creates a real link; three engine cases need it | runs on a workstation without an explicit request; the Windows runners of the CI run it in every job |

- Nothing is installed as a side effect of a build, a test or a check. Preview first with `-WhatIf`.
- Pins come from the locks under `build/`: see [build-locks](build-locks.md). The .NET SDK: see [dotnet](dotnet.md).
- A setup script changes no profile and no persistent setting unless that is its stated purpose.

## Editor and Git attributes

```ini
# .editorconfig
[*]
charset = utf-8
end_of_line = lf
insert_final_newline = true
```

- `.gitattributes` declares `* text=auto eol=lf`, marks binaries as binary, and turns whitespace checks off for `third_party`, `licenses` and `provenance`.
- A new binary type gets its `binary` line before the first file of that type is committed.
- Never weaken these two files to make a diff pass. Fix the file that violates them: see [coding](coding.md).
- `.vscode/tasks.json` only launches scripts under `scripts/`. It holds no logic of its own.

## Local state

- Reports, caches and temporary files live outside the checkout: see [reporting](reporting.md).
- The workspace `.env` is local and private: see [environment](environment.md).
- `artifacts/` is ignored and holds CI outputs. A one-off script goes in the ignored `.claude_tmp/`, previews with `-WhatIf`, and is removed afterwards: see [AGENTS.md](../AGENTS.md) rules 11 and 12.

## Host differences

Windows, Linux glibc and Linux musl hosts behave differently for paths, long names and file modes: see [platforms](platforms.md).
