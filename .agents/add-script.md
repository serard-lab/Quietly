---
kind: procedure
scopes: scripts/**, docs/scripts/**, test/scripts/**
facets: coding, testing, documentation
---
# Procedure: add an automation script

Rules: [scripts](scripts.md), [script-docs](script-docs.md), [script-tests](script-tests.md). A script that becomes a gate also follows [add-check](add-check.md).

## Before

Search `scripts/` and its [index](../docs/scripts/README.md) for a script to extend. A new script is the second choice.

## Steps

1. Write the library `scripts/lib/<Name>.psm1`: every function, with help, and one literal `Export-ModuleMember -Function` list.
2. Write the entry point `scripts/<Verb>-<Noun>.ps1`: parameters, the preview guard, one import, calls. No logic.

```powershell
#requires -Version 7.7
<# .SYNOPSIS, one .PARAMETER per parameter #>
[CmdletBinding(SupportsShouldProcess)]
param([string]$WorkspaceRoot=[IO.Path]::GetDirectoryName($PSScriptRoot))
Set-StrictMode -Version Latest
if(!$PSCmdlet.ShouldProcess($PSCommandPath,'Execute automation: <Verb>-<Noun>')){return}
$ErrorActionPreference='Stop'
Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/<Name>.psm1')) -DisableNameChecking -ErrorAction Stop
<Verb>-Quiet<Noun> -WorkspaceRoot $WorkspaceRoot
```

A real pair to copy from: `scripts/Get-AgentInstructions.ps1` and `scripts/lib/AgentInstructions.psm1`.

3. Write the unit tests `test/scripts/unit/lib/<Name>.Tests.ps1`: examples with exact error codes, properties, fuzzing of every parser.
4. Write the integration test `test/scripts/integration/entrypoints/<Name>.Tests.ps1`: the entry point in a child process, its failure, its `-WhatIf`, and proof that a read-only script writes nothing.
5. Register the library in `test/scripts/psmutant.config.json` and in `test/scripts/coverage.targets.psd1`.
   - Append it at the end of `mutate`, without `_minutes`, and list its unit tests under `tests`. CI deals its batches in that order: an inserted module can move others to a batch whose cache has no report for them.
   - Add `_inputs` for every file outside `scripts/` and `test/scripts/` that its unit tests read.
6. Write the docs `docs/scripts/<Verb>-<Noun>.md` and `docs/scripts/lib/<Name>.md`: purpose and usage, dependencies and side effects, critical review and verdict.
7. Regenerate the derived documents:

```powershell
pwsh -NoProfile -File scripts/Sync-ScriptContracts.ps1 -Apply     # contract blocks, preview-support.md
pwsh -NoProfile -File scripts/Sync-ScriptsReadme.ps1 -Apply       # docs/scripts/README.md
pwsh -NoProfile -File scripts/Sync-DocsCredits.ps1 -Apply         # credits blocks
```

8. Run the tests and the gates. Mutation runs in CI, not on the workstation: see [testing](testing.md).

```powershell
pwsh -File scripts/Invoke-ScriptsTests.ps1 -Kind Unit -Path unit/lib/<Name>.Tests.ps1
pwsh -File scripts/Invoke-ScriptsTests.ps1 -Kind Integration -Path integration/entrypoints/<Name>.Tests.ps1
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1
```

9. After the push, read the survivors of the hosted batch: see [script-tests](script-tests.md). Kill each one with a test, or declare an equivalent one with its reason. Then rerun step 8.
10. Reference the script from the `.agents` file that owns its subject: see [agent-instructions](agent-instructions.md).

## Traps

- A variable set in `BeforeDiscovery` exists only for `-ForEach` data, not inside an `It` body.
- A property generator that returns a nested array hides a type error: cast the list.
- The `Resources` check goes stale when a quoted test line moves: run `Sync-ResourcesReadme.ps1 -Apply`.
- A filtered test run is partial. It proves the files you named, nothing else.

## Done when

- `Invoke-WorkspaceChecks.ps1` reports every check as `Success`.
- The hosted mutation batch reports 100 % with no surviving mutant. Until it ran, the report says that this proof is missing.
- Both docs exist and the generated blocks are current.
- The report states what ran, with the seed, and what did not.
