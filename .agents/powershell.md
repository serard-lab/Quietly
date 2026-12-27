---
kind: scope
scopes: **/*.ps1, **/*.psm1, **/*.psd1
facets: coding, errors, platforms
---
# PowerShell sources

Every-language rules: [coding](coding.md). Automation scripts add their own contract: [scripts](scripts.md).

## Shape of a function

```powershell
#requires -Version 7.7
Set-StrictMode -Version Latest

function Get-QuietReportPath {
    <#
    .SYNOPSIS
    Returns the report path of one workspace.
    .PARAMETER WorkspaceRoot
    Checkout or exported staged snapshot.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkspaceRoot)
    [IO.Path]::Combine($WorkspaceRoot,'report.json')
}
```

- Every `.ps1` and `.psm1` opens with the two lines above: `#requires -Version` of the latest stable PowerShell, then `Set-StrictMode -Version Latest`. The version is the `Major.Minor` of the `StableVersion` of `build/powershell-hosts.lock.json`.
- A source with a `param` block, a `using` statement or a named block keeps help and attributes after line 1 and declares strict mode as its first statement after them. No other `Set-StrictMode` command.
- The one exception is `scripts/Initialize-PowerShellHost.ps1`, which requires 7.6 and imports no library.
- Comment-based help in English: a synopsis that states the purpose, and one entry per parameter. No objective header.
- `[CmdletBinding()]` and typed, validated parameters. An entry point, a `.ps1` with a `param` block, sets `$ErrorActionPreference='Stop'`; a dot-sourced part never does.
- The body of `dynamicparam`, `[ValidateScript()]`, `[ArgumentCompleter()]` or `Register-ArgumentCompleter` is one call to a named function: see [powershell-blocks](powershell-blocks.md).

## Rules

| Do | Not |
| --- | --- |
| `[IO.Path]::Combine($a,'b')` | `Join-Path` |
| `Import-Module $path -DisableNameChecking -ErrorAction Stop` | a bare `Import-Module` |
| `throw 'ReportRootMissing'` | `Write-Error` and continue |
| `-ceq`, `-cmatch`, `-cnotin` for identifiers, paths and codes | the case-insensitive defaults |
| `\A` and `\z` in a validating pattern | `^` and `$` |
| `@(...)` around a result that must be an array | relying on pipeline unrolling |
| `[IO.File]::WriteAllText($path,$text,[Text.UTF8Encoding]::new($false))` | `Out-File`, `Set-Content` defaults |

Under strict mode, reading something absent throws. Read optional data so that absence is a value:

| Do | Not |
| --- | --- |
| `$h['Key']`, `$m['A']?['B']` | `$h.Key` for a key that may be absent |
| `$o.PSObject.Properties['X']?.Value` | `$o.X` on parsed JSON |
| `ForEach-Object {$_.Name}` | `@($list).Name`, `ForEach-Object Name` |
| a loop, or `Measure-Object -Sum` without `-Property` | `($x\|Measure-Object P -Sum).Sum` |

- Read manifests, profiles, policies and dotenv files as inert data. Never dot-source or evaluate them.
- A module exports with one literal `Export-ModuleMember -Function` list.
- A `.psd1` is data. A product manifest declares its `PrivateData.Quietly` keys: see [workspace](workspace.md).
- Keep the profile of a `pwsh` process only where the operation needs it, as local monitored tests do.

## Analysis and tests

```powershell
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check PowerShellSources # help and syntax of every source
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check ScriptAnalyzer # pinned analyzer, shrink-only baseline
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check PowerShellStrictness # #requires, strict mode, Stop, no ForEach-Object Name, no inline host block
```

- A new analyzer finding blocks. Fix it; do not extend the baseline.
- `scripts/Sync-PowerShellStrictness.ps1 -Apply` rewrites the sources that `PowerShellStrictness` rejects, after a `-WhatIf`, except a script block that PowerShell calls.
- Tests are Pester files run by the launchers, never by a global Pester: see [script-tests](script-tests.md) and [testing](testing.md).
