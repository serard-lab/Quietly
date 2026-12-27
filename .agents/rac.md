---
kind: facet
scopes: **
facets: rac
---
# Requirements as code (RAC)

A `RAC-<AREA>-<NNN>` identifier names one automation requirement that code enforces: a script, a check or a test. Cite the identifier in reviews, docs and comments instead of restating the rule. Acceptance evidence and static-check limits: [automation contracts](../docs/README-automation-contracts.md).

| ID | Requirement | Gate | Detail |
| --- | --- | --- | --- |
| RAC-BUILD-001 | One solution build, then `dotnet publish --no-build` per declared output | `Build-Workspace.ps1` | [workspace](workspace.md) |
| RAC-PS-001 | A new script supports `-WhatIf` and `-Confirm` | `Test-ScriptShouldProcess.ps1` | [scripts](scripts.md) |
| RAC-PS-002 | No objective header; purpose in comment-based help | `Test-ScriptContracts.ps1` | [scripts](scripts.md) |
| RAC-PS-003 | Functions in `scripts/lib`; entry points only orchestrate | `Test-ScriptLayout.ps1` | [scripts](scripts.md) |
| RAC-PS-004 | `Verb-Noun` names, `.profile.psd1` data, `System.IO.Path` | `Test-ScriptLayout.ps1` | [scripts](scripts.md) |
| RAC-PR-001 | One PR comment after each authorized push | `Push-Workspace.ps1` | [git](git.md) |
| RAC-ENV-001 | One shared local and GitHub configuration resolution | `Initialize-CiEnvironment.ps1` | [environment](environment.md) |
| RAC-WF-001 | A workflow change updates its doc and receipt | `Test-GitHubWorkflowDocs.ps1` | [workflows](workflows.md) |
| RAC-RES-001 | A resource change regenerates the inventory | `Test-Resources.ps1` | [resources](resources.md) |
| RAC-NET-001 | .NET tooling previews probe and write nothing | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |
| RAC-NET-002 | Official metadata, stable by default, failures stay Unknown | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |
| RAC-NET-003 | Hash-verified portable SDK in its own directory | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |
| RAC-NET-004 | Only the selected `global.json` files change | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |
| RAC-NET-005 | Verified SDK before a pin, backups, atomic writes | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |
| RAC-NET-006 | Image pulls and session activation are opt-in | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |
| RAC-NET-007 | Tooling is engine-independent; evidence is focused | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |
| RAC-NET-008 | CI locks follow `global.json` with canonical hashes | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |
| RAC-NET-009 | Runtime versions change per explicit target framework | `Invoke-ScriptsTests.ps1` | [dotnet](dotnet.md) |

## Reading one

`RAC-PS-004` is the fourth requirement of the area `PS`, PowerShell automation. Its row gives the rule in one line, the gate that fails when the rule is broken, and the file that holds the operational detail.

| Area | Subject |
| --- | --- |
| `BUILD` | workspace build and distributions |
| `PS` | PowerShell automation scripts |
| `PR` | pull request reporting |
| `ENV` | environment resolution |
| `WF` | GitHub workflows |
| `RES` | resources |
| `NET` | .NET SDK tooling |

## Examples

```powershell
# RAC-PS-003 and RAC-PS-004, rejected: an entry point named get_agent_instructions, with a function and Join-Path
function Get-Instructions { Join-Path $root 'AGENTS.md' }

# accepted: scripts/Get-AgentInstructions.ps1 orchestrates, scripts/lib/AgentInstructions.psm1 holds the functions
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/AgentInstructions.psm1')) -DisableNameChecking -ErrorAction Stop
Get-QuietAgentInstructionFiles -WorkspaceRoot $WorkspaceRoot
```

```powershell
# RAC-PS-001: guard before the first effect
[CmdletBinding(SupportsShouldProcess)]
param([string]$Path)
if(!$PSCmdlet.ShouldProcess($Path,'Write the report')){return}
```

```powershell
# RAC-ENV-001: explicit option, then the checkout .env, then discovery
pwsh -NoProfile -File scripts/Invoke-ContainerCi.ps1 -Suite Core -ContainerRuntime docker
```

## Adding or changing one

1. Take the next free number of its area. Never reuse or renumber an identifier.
2. Ship the gate with the rule: a check registered in `Invoke-WorkspaceChecks.ps1`, or a test, with generated inputs, malformed input and targeted mutations.
3. Add its row here, the operational detail in the owning file, and the acceptance evidence in the automation contracts.
4. `Test-AgentInstructions.ps1` fails when a cited identifier has no row here, or when no other file cites a row.
