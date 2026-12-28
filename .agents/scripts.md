---
kind: scope
scopes: scripts/**
facets: rac, coding, testing, documentation
---
# Repository scripts

Docs: [script-docs](script-docs.md). Tests: [script-tests](script-tests.md). Adding one: [add-script](add-script.md), [add-check](add-check.md).

## Layout (RAC-PS-003, RAC-PS-004)

```powershell
# scripts/Get-AgentInstructions.ps1, shortened: entry point, orchestration only
#requires -Version 7.7
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: Get-AgentInstructions')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/AgentInstructions.psm1')) -DisableNameChecking -ErrorAction Stop
Get-QuietAgentInstructionFiles -WorkspaceRoot $WorkspaceRoot

# scripts/lib/AgentInstructions.psm1, shortened: every function, explicit exports, no effect at import
#requires -Version 7.7
Set-StrictMode -Version Latest
function Get-QuietAgentInstructionFiles { param([Parameter(Mandatory)][string]$WorkspaceRoot) <# ... #> }
Export-ModuleMember -Function Get-QuietAgentInstructionFiles
```

The first lines are those of [powershell](powershell.md).

- `scripts/**/*.ps1` holds entry-point orchestration only: no function, even in a nested script block.
- `scripts/lib/**/*.psm1` holds every function. Keep exports and dependencies explicit, and imports free of business effects.
- Name entry points `Verb-Noun`: capitalized alphabetic verb, alphanumeric noun. Custom verbs such as `Commit` are allowed.
- Store inert run-profile data as `.profile.psd1`.
- Reuse a loaded helper module; never force a reload that removes the caller's commands.
- When several libraries serve one purpose and their use grows, tell the user that they could become a companion module. Do not extract them unasked.
- `Test-ScriptLayout.ps1` enforces this layout without executing a source, independently of legacy preview waivers.

## Preview (RAC-PS-001)

- A new executable script supports `-WhatIf` and `-Confirm` wherever possible: `CmdletBinding(SupportsShouldProcess)` and `$PSCmdlet.ShouldProcess` before any effect.
- Add a runtime no-write preview test.
- Function-only libraries delegate effects to their caller.
- A purely read-only entry point needs a justified, hash-bound exception in `build/script-shouldprocess.json`.
- `Test-ScriptShouldProcess.ps1` enforces this for new scripts; `-NoScriptShouldProcessCheck` reports its omission. The frozen legacy inventory stays explicitly unqualified; never extend it to waive a new script.

## Elevation

- A script asks for elevation only when that is its stated purpose, or under an explicit switch: `Invoke-ScriptsTests.ps1 -AllowElevationPrompt`. A build, a test or a check never prompts on its own, with or without a monitor.
- A unit test asserts that the default run passes no permission to prompt, and doubles every elevation.

## Help and output (RAC-PS-002)

- No `# Objective:` comment header in a script, and no line that announces the objective when it starts. Describe the purpose in English comment-based help.
- `Sync-ScriptContracts.ps1 -Apply` regenerates the execution contracts. `Test-ScriptContracts.ps1` checks them; `-NoScriptContractsCheck` reports its omission.
- Progress lines and summaries carry no objective tag. What a script prints, and what it never captures: [reporting](reporting.md).
- This rule covers script sources and their output. The `# Objective:` line that an agent writes above its own `quiet` command belongs to the product usage: see [agent-docs](agent-docs.md).

## Native tools

- CI and build orchestration calls tools directly through the engine-independent `scripts/lib/Ci.Process.psm1`.
- It never loads the Quietly engine and never discovers pump or `quiet` aliases to run a tool.
- One exception dogfoods the product: `Invoke-ScriptsTests.ps1` runs each work item through `Invoke-Quietly` when `Resolve-QuietScriptsTestEngine` finds the checkout's engine built and current. Otherwise it starts the workers itself. `scriptsTests.quietly` in `.container.yaml` (or `-Quietly`) can require (`on`) or forbid (`off`) the engine; only `on` fails a run without it.
- Where scripts run `pwsh`, host or container, is read from `.container.yaml` and the untracked `.container.local.yaml` ([ContainerConfiguration](../docs/scripts/lib/ContainerConfiguration.md)); an unset value is probed.
- `Initialize-CiProcess.ps1` is only a compatibility entry point: it defines no alias, provider catalogue or analysis contract.
- Product functional and import tests may load the product as their subject.

## Check registry

```powershell
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 # every check, in order
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check ScriptLayout # one check
```

- `Invoke-WorkspaceChecks.ps1` is the single ordered registry for local validation, `Commit-Workspace.ps1`, the prepared index and the `source-checks` job of `companions-ci.yml`. Register a new check there, once.
- `-SkipCheck` reports an explicit omission; it never marks a check successful.
- Under `-WhatIf`, a check that returns no result is reported as `Preview`, never as `Success`.
- `-NoSyncChecks` skips documentation checks and retains script safety, including layout validation.
- `-NoAll` checks the exported prepared index, with its manifests and policy, not the unstaged fixes.
- A new policy assertion ships with generated inputs, malformed syntax and targeted mutations.
