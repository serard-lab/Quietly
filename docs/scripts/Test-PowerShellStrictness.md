# Test-PowerShellStrictness.ps1

<!-- script-source:begin -->
Source file: [`Test-PowerShellStrictness.ps1`](../../scripts/Test-PowerShellStrictness.ps1)
<!-- script-source:end -->

## Purpose and usage

```powershell
pwsh -NoProfile -File scripts/Test-PowerShellStrictness.ps1
pwsh -NoProfile -File scripts/Test-PowerShellStrictness.ps1 -WorkspaceRoot <snapshot>
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check PowerShellStrictness
```

Checks that every `.ps1` and `.psm1` file of the workspace is strict and requires the latest
stable PowerShell, using [PowerShellStrictness.psm1](lib/PowerShellStrictness.md):

- Line 1 is exactly `#requires -Version <Major.Minor>`, where `<Major.Minor>` comes from the `StableVersion` of
  `build/powershell-hosts.lock.json` (7.7 for the lock `7.7.1`). A patch up to that version is accepted.
  `scripts/Initialize-PowerShellHost.ps1` is the one exception and requires 7.6: it runs on the
  preinstalled pwsh of a runner to install the locked one.
- Line 2 is exactly `Set-StrictMode -Version Latest`, the first statement: no function definition, comment or
  blank line before it, so a module never declares it at its end. PowerShell wants a `param` block, `using`
  statements and named blocks (`begin`, `process`, `end`) before any statement, so a source that has one keeps
  its help and attributes after line 1 and declares strict mode as its first statement after them.
- No other `Set-StrictMode` command anywhere in the file, since it may lower or turn off strict mode.
- An entry point, a `.ps1` file with a `param` block other than a `*.Tests.ps1` one, assigns `'Stop'` to
  `$ErrorActionPreference` in a top-level statement.
- No `ForEach-Object`, `%` or `foreach` command binds `MemberName`: under `-WhatIf`, `ForEach-Object Name`
  outputs nothing. Write `ForEach-Object {$_.Name}`.
- A script block that PowerShell calls itself (`dynamicparam`, `[ArgumentCompleter()]`, `[ValidateScript()]`,
  `Register-ArgumentCompleter`) is one call to a named function, and nothing else; in an entry point, it first imports
  the library of that function. [What counts as code](lib/PowerShellStrictness.md#script-blocks-that-powershell-calls).

`WorkspaceRoot` defaults to the checkout. On success the script returns
`{Check='PowerShellStrictness'; Files; LatestVersion; State='Success'}`. Otherwise it throws one
`PowerShellStrictnessInvalid` error that lists every violation, in path order:

```text
PowerShellStrictnessInvalid: scripts/Get-Lax.ps1: RequiresVersionOutdated 7.6 < 7.7; scripts/Get-Lax.ps1: StrictModeMissing
```

A workspace without `src` and without the lock is `NotApplicable`. One with `src` but no lock fails
with `PowerShellStrictnessLockMissing`. [Sync-PowerShellStrictness.ps1](Sync-PowerShellStrictness.md)
rewrites the sources that fail, except for the code of such a script block, which a person moves into a function.

## Dependencies and effects

Imports only its library. Reads the lock and the sources as text and parses them with the
PowerShell parser: no inspected file is imported, dot-sourced or executed. It writes nothing,
starts no process and needs no network, build or test tools. `-WhatIf` inspects too, since the
inspection has no effect to hold back.

It is the `PowerShellStrictness` check of [Invoke-WorkspaceChecks.ps1](Invoke-WorkspaceChecks.md),
so [Commit-Workspace.ps1](Commit-Workspace.md) runs it on the staged snapshot of every commit.

## Critical review

- The guard `scripts/Test-PowerShellStrictness.ps1:23` lets `-WhatIf` through. The registry calls
  each check in the same session, so a commit preview passes `WhatIfPreference` on; a guard that
  returned early would inspect nothing, and the registry would report the check as `Preview`,
  unproven, in every commit preview.
- The rule follows the lock: when `Update-PowerShellCiLock.ps1` moves `StableVersion` to a new minor
  version, every source fails until `Sync-PowerShellStrictness.ps1 -Apply` raises its `#requires`.
- The bootstrap exception is a fixed path in the library, not a list in a file: a second exception
  needs a code change and its review.

## Verdict

Correct, read-only and fully tested. A blocking check of every commit.

<!-- script-contract:begin -->
## Execution contract

Purpose: Checks strict mode first, the latest stable PowerShell, Stop in entry points, no member name passed to ForEach-Object and no code in the script blocks that PowerShell calls, in every script and module.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
