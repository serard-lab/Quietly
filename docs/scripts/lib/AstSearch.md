# AstSearch.psm1

<!-- script-source:begin -->
Source file: [`lib/AstSearch.psm1`](../../../scripts/lib/AstSearch.psm1)
<!-- script-source:end -->

## Purpose and usage

The one way the repository's checks search a parsed PowerShell source for nodes of a type. `Ast.FindAll` calls its predicate once per node of the tree; a script block predicate costs a PowerShell invocation per node, which adds up to seconds over a workspace. This library compiles the type test into a delegate, once per type and process, so only the matching nodes reach PowerShell, where the caller filters them.

| Export | Contract |
| --- | --- |
| `Find-QuietAst` | Returns every node of `-Type` (or of a type that derives from it) in `-Ast`, that node included, in source order. Nested script blocks and function bodies are searched unless `-TopLevel` is given, as `Ast.FindAll` does with its second argument. Error: `AstSearchTypeInvalid: <type>`. |
| `Get-QuietAstTypePredicate` | Returns the compiled `Func[Ast,bool]` that tells whether a node is of `-Type`. The same delegate comes back for a type on every call of the process. Error: `AstSearchTypeInvalid: <type>`, for a type that does not derive from `System.Management.Automation.Language.Ast`. |

```powershell
Import-Module ([IO.Path]::Combine($PSScriptRoot,'AstSearch.psm1')) -DisableNameChecking -ErrorAction Stop
foreach($command in Find-QuietAst -Ast $ast -Type ([Management.Automation.Language.CommandAst])){
    if($command.GetCommandName() -ceq 'Export-ModuleMember'){$command}
}
```

A caller that must keep thousands of nodes out of a PowerShell loop passes the predicate to `Ast.FindAll` itself and works on the result with .NET collections, as [ScriptsInventory.psm1](ScriptsInventory.md) does.

## Dependencies and side effects

No import, no file, process or network access. The predicate cache lives in the module scope, is created at the first call and is never written to disk.

## Critical review and verdict

- Measured on the repository, Windows x64, PowerShell 7.7.1: the 142,592 string constants of the 225 script test files take 5.2 s with a script block predicate and 0.1 s with the compiled one.
- Users: [ScriptsInventory.psm1](ScriptsInventory.md), [PowerShellStrictness.psm1](PowerShellStrictness.md), [ScriptShouldProcess.psm1](ScriptShouldProcess.md), [ScriptReview.psm1](ScriptReview.md) and [Sync-ScriptContracts.ps1](../Sync-ScriptContracts.md). The other `FindAll` calls of `scripts/lib` run on few or small trees and keep their script block.
- Only a type test is compiled. A condition on a node's members stays in PowerShell, after the search, so the library never compiles arbitrary code.

Verdict: fit for purpose.

## Tests

- [`unit/lib/AstSearch.Tests.ps1`](../../../test/scripts/unit/lib/AstSearch.Tests.ps1): nested and top-level searches, derived types, a search from an inner node, empty results, refused types with exact error codes, the cached delegate, and a seeded property (200 cases) that compares `Find-QuietAst` with `Ast.FindAll` and a script block, nested or not, over generated sources.
- Mutation target `AstSearch`, `Break` 100.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns the compiled predicate that tells whether an AST node is of one type, built once per type and process.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
