# ScriptsInventory.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptsInventory.psm1`](../../../scripts/lib/ScriptsInventory.psm1)
<!-- script-source:end -->

## Purpose and usage

Pure functions behind [Test-ScriptsInventory.ps1](../Test-ScriptsInventory.md). Importing the module has no side effect. Nothing here starts a process or writes a file.

| Export | Contract |
| --- | --- |
| `Get-QuietScriptsLibraryExports` | Parses each `lib/*.psm1` (top level only, file-name order) and returns `{Key, Library, Name}` per name of its single `Export-ModuleMember -Function` list, in declaration order. The export command must use the exact spelling `Export-ModuleMember`. Names must be literal ASCII `Verb-Noun` strings. Errors: `ScriptsInventoryPathInvalid: scripts-root`, and `ScriptsInventoryExportsInvalid: lib/<File> <reason>`, where the reason is `does not parse`, `has <n> Export-ModuleMember`, `exports no -Function list` or `exports <text>` (a wildcard, variable, array expression or malformed name). |
| `Get-QuietScriptsTestInventory` | Adds `Tests` to each export: the `*.Tests.ps1` paths under the tests root, relative, with `/` and in path order, whose parsed source names the export. A test names it when the name, case ignored, is a whole string constant at any depth: a command or a bare argument (`Get-Foo`, `Mock Get-Foo`, `Should -Invoke Get-Foo`), or a quoted string (`-CommandName 'Get-Foo'`), inside `It` blocks and functions too. A comment, a longer string such as an `It` title, or a longer word does not count. A file that does not parse is read from the partial tree the parser returns. Error: `ScriptsInventoryPathInvalid: tests-root`. |
| `Read-QuietScriptsTestInventoryBaseline` | Reads strict UTF-8 JSON `{SchemaVersion: 1, Untested: [...]}` with exactly these two keys. Errors: `ScriptsInventoryBaselineMissing`, and `ScriptsInventoryBaselineInvalid: <reason>`, where the reason is `syntax`, `shape`, `key` (not `lib/<File>.psm1::<Verb-Noun>`) or `order` (unsorted or duplicated). |
| `Compare-QuietScriptsTestInventory` | Returns `{Passed, Exports, Tested, Baselined, New, Stale, Pruned}`. `New` lists the untested exports that are missing from the baseline, sorted. `Stale` lists the baseline keys that are now tested or no longer exported, in baseline order. `Pruned` is the baseline restricted to the keys that are still untested, so it never gains a key. Keys compare ordinally. |

## Dependencies and side effects

Only the PowerShell parser, [AstSearch.psm1](AstSearch.md), `ConvertFrom-Json` and .NET file reads.

The inventory converts the host directory separator in relative test paths to `/` before emitting them.

## Critical review and verdict

Requiring a single literal export list keeps the inventory exact. A module that computes its exports would make the ratchet unverifiable, so it is rejected instead of skipped. The reference scan is a syntactic proxy, and line coverage and mutation complement it (see [the check](../Test-ScriptsInventory.md)).

Fixed finding: the scan used to run one regular expression per export over the raw text of every test file, through a `Where-Object` pipeline: 553 exports by 225 files took 65 s of the 119 s of the whole check registry. It also counted a name that a comment or an `It` title held. Each test file is now parsed once, its string constants are intersected with the export names in .NET sets, and each export is one dictionary lookup: about 2 s. On the repository the change removed 48 test files from the lists of some exports, and made no export untested.

Tests: `test/scripts/unit/lib/ScriptsInventory.Tests.ps1` checks:
- discovery order over generated modules, with non-module and nested files ignored;
- ten rejection cases and fuzzed module text, where only typed errors are allowed;
- reference matching against an oracle over generated statements (commands, quoted names, `It` blocks, comments, titles and longer words), plus a table of boundary cases, path order, a file that does not parse and an empty file;
- a baseline round-trip and seventeen rejection cases, plus fuzzed documents;
- the comparison property against an oracle: `New`, `Stale`, `Pruned` ⊆ baseline, and counts.

<!-- script-contract:begin -->
## Execution contract

Purpose: Returns {Key, Library, Name} for every function a scripts/lib module exports through its single literal Export-ModuleMember.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
