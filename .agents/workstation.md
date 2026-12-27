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
pwsh -File scripts/Invoke-WorkspaceCi.ps1 -SkipBuild -Suite Git # visible monitor; -Suite All for every companion
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 # the gates a commit runs
```

- `Initialize-Workspace.ps1` verifies the monorepo structure and optionally restores Core's pinned resources.
- Rebuild before a run when binaries are missing or stale, and use a fresh process: a session may hold old assemblies.

## Setup scripts

| Script | Sets up |
| --- | --- |
| `Install-DevelopmentWorkstation.ps1` | a complete workstation for the detected host |
| `Initialize-PowerShellHost.ps1` | the checksum-pinned PowerShell archive, extracted, never installed |
| `Initialize-TestTools.ps1`, `Initialize-Profilers.ps1` | the pinned test and diagnostic tools, in an isolated cache |
| `Install-DotNet.ps1` | the pinned SDK in its own version directory: see [dotnet](dotnet.md) |
| `Sync-DevelopmentEditorExtensions.ps1` | the editor extension inventory |
| `Set-WslConfiguration.ps1`, `New-WslTemplate.ps1` | WSL files from the `.wsl/` templates; a personal template stays in the ignored `.wsl/local/` |
| `New-`, `Set-`, `Start-`, `Stop-`, `Restart-PodmanMachine.ps1`, `Switch-Podman.ps1` | Podman machines; the selected one goes to the untracked `.container.local.yaml` |
| `Remove-DuplicateClaudeProjects.ps1` | `.claude.json`, without the projects it lists under both `c:/` and `C:/` |
| `Enable-WindowsSymbolicLinks.ps1` | Windows Developer Mode, which three engine cases need; the Windows runners of the CI run it in every job |

- What each one writes, backs up and never does: its doc, from the [index](../docs/scripts/README.md).
- An `Initialize-*` script only fills an isolated cache. Every other one changes the machine: run it on explicit request only, after its `-WhatIf`.
- Nothing is installed as a side effect of a build, a test or a check.
- Pins come from the locks under `build/`: see [build-locks](build-locks.md).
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

- Reports and temporary files live in the ignored `.tmp/`: see [reporting](reporting.md).
- The workspace `.env` is local and private: see [environment](environment.md).
- `artifacts/` is ignored and holds CI outputs. A one-off script follows rules 11 and 12 of [AGENTS.md](../AGENTS.md), and is removed afterwards.
- Paths, long names and file modes differ between hosts: see [platforms](platforms.md).
