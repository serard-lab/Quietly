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

- Every `.ps1` and `.psm1` opens with the two lines above: `#requires -Version` of the latest stable PowerShell, the `Major.Minor` of the `StableVersion` of `build/powershell-hosts.lock.json`, then `Set-StrictMode -Version Latest`. PowerShell wants a `param` block, `using` statements and named blocks before any statement, so a source that has one keeps help and attributes after line 1 and declares strict mode as its first statement after them. No other `Set-StrictMode` command. The one exception is `scripts/Initialize-PowerShellHost.ps1`: it runs on the preinstalled pwsh of a runner, so it requires 7.6 and imports no library.
- Comment-based help in English: a synopsis that states the purpose, and one entry per parameter. No objective header.
- `[CmdletBinding()]` and typed, validated parameters. An entry point, a `.ps1` with a `param` block, sets `$ErrorActionPreference='Stop'`; a dot-sourced part never does.

## Script blocks that PowerShell calls

```powershell
dynamicparam {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
    New-QuietWorkspaceLauncherParameter -WorkspaceRoot ([IO.Path]::GetDirectoryName($PSScriptRoot)) -BoundParameter $PSBoundParameters -Scope Container
}
```

- The body of `dynamicparam`, `[ValidateScript()]`, `[ArgumentCompleter()]` or `Register-ArgumentCompleter` is one call to a named function, and nothing else. An entry point, which holds no function, first imports the library of that function.
- PowerShell runs such a block itself: no test can call it alone or double what it uses, and mutation judges neither a `param()` line nor an entry point. The function gets its own unit tests, its rejections included.
- Pass what the block receives (`$_`, `$PSBoundParameters`) as arguments; read, compare and choose in the function. A completer passes `$PSBoundParameters`, which holds its five parameters.
- The `PowerShellStrictness` check enforces this (`InlineBlock`): an argument is a variable, a constant or an `[IO.Path]` call. Review the rest: a cmdlet instead of a function, a block that `Register-ArgumentCompleter` takes from a variable.

## Rules

| Do | Not | Why |
| --- | --- | --- |
| `[IO.Path]::Combine($a,'b')` | `Join-Path` | same result on every host, no provider lookup |
| `Import-Module $path -DisableNameChecking -ErrorAction Stop` | a bare `Import-Module` | a failed import must stop the script |
| `throw 'ReportRootMissing'` | `Write-Error` and continue | coded, terminating errors: see [errors](errors.md) |
| `-ceq`, `-cmatch`, `-cnotin` for identifiers, paths and codes | the case-insensitive defaults | the same answer on Windows and Linux |
| `\A` and `\z` in a validating pattern | `^` and `$` | `$` accepts a trailing newline |
| `@(...)` around a result that must be an array | relying on pipeline unrolling | one item is not a scalar by accident |
| `[IO.File]::WriteAllText($path,$text,[Text.UTF8Encoding]::new($false))` | `Out-File`, `Set-Content` defaults | UTF-8 without BOM, LF kept |

Under strict mode, reading something absent throws. Read optional data so that absence is a value:

| Do | Not | Why |
| --- | --- | --- |
| `$h['Key']`, `$m['A']?['B']` | `$h.Key` for a key that may be absent | a member read of an absent key throws |
| `$o.PSObject.Properties['X']?.Value` | `$o.X` on parsed JSON | an absent property throws |
| `ForEach-Object {$_.Name}` | `@($list).Name`, `ForEach-Object Name` | enumerating an empty list throws; under `-WhatIf`, `ForEach-Object Name` outputs nothing |
| a loop, or `Measure-Object -Sum` without `-Property` | `($x\|Measure-Object P -Sum).Sum` | with `-Property` and no input it outputs nothing |

- Read manifests, profiles, policies and dotenv files as inert data. Never dot-source or evaluate them.
- A module exports with one literal `Export-ModuleMember -Function` list: the inventory check parses it.
- A `.psd1` is data. A product manifest declares its `PrivateData.Quietly` keys: see [workspace](workspace.md).
- Start native tools through the process library of [scripts](scripts.md), never through the product engine in automation.

## Sessions

- One fresh `pwsh` process per command. A long-lived session may hold stale assemblies and stale module versions.
- `-NoProfile`, except where the operation needs the profile, as local monitored tests do.

## Analysis and tests

```powershell
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check PowerShellSources   # help and syntax of every source
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check ScriptAnalyzer      # pinned analyzer, shrink-only baseline
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check PowerShellStrictness # #requires, strict mode, Stop, no ForEach-Object Name, no inline host block
```

- A new analyzer finding blocks. Fix it; do not extend the baseline.
- The `PowerShellStrictness` check enforces the requirement, strict mode, the entry point's `Stop`, the script block form of `ForEach-Object` and the script blocks that PowerShell calls on every commit. `scripts/Sync-PowerShellStrictness.ps1 -Apply` rewrites the sources it rejects, after a `-WhatIf`, but never such a block.
- Tests are Pester files run by the launchers, never by a global Pester: see [script-tests](script-tests.md) and [testing](testing.md).
