---
kind: scope
scopes: **/*.ps1, **/*.psm1
facets: coding, testing
---
# Script blocks that PowerShell calls

Every other rule for a PowerShell source: [powershell](powershell.md).

```powershell
dynamicparam {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'lib/WorkspaceProjects.psm1')) -DisableNameChecking -ErrorAction Stop
    New-QuietWorkspaceLauncherParameter -WorkspaceRoot ([IO.Path]::GetDirectoryName($PSScriptRoot)) -BoundParameter $PSBoundParameters -Scope Container
}
```

## Rules

- The body of `dynamicparam`, `[ValidateScript()]`, `[ArgumentCompleter()]` or `Register-ArgumentCompleter` is one call to a named function, and nothing else.
- An entry point, which holds no function, first imports the library of that function, as above.
- Pass what the block receives (`$_`, `$PSBoundParameters`) as arguments; read, compare and choose in the function.
- A completer passes `$PSBoundParameters`, which holds its five parameters.

## Why

- PowerShell runs such a block itself: no test can call it alone or double what it uses.
- Mutation judges neither a `param()` line nor an entry point.
- The function gets its own unit tests, its rejections included: see [script-tests](script-tests.md).

## Enforcement

- The `PowerShellStrictness` check enforces this on every commit (`InlineBlock`): an argument is a variable, a constant or an `[IO.Path]` call.
- Review what the check cannot see: a cmdlet instead of a function, a block that `Register-ArgumentCompleter` takes from a variable.
- `scripts/Sync-PowerShellStrictness.ps1 -Apply` never rewrites such a block: move its body into a function by hand.
