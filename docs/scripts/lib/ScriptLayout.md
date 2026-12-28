# ScriptLayout.psm1

<!-- script-source:begin -->
Source file: [`lib/ScriptLayout.psm1`](../../../scripts/lib/ScriptLayout.psm1)
<!-- script-source:end -->

## Purpose and exported command

`Test-QuietScriptLayout -WorkspaceRoot <checkout>` implements RAC-PS-004 for the
[read-only entry point](../Test-ScriptLayout.md). It recursively visits `scripts`, rejects
links before following directories, parses UTF-8 PowerShell syntax and aggregates violations.
It exports only `Test-QuietScriptLayout`. Import defines functions without business effects.

## Contract and dependencies

Uses the PowerShell AST, `Get-ChildItem` and `System.IO.Path`; no native executable,
product engine, external package or network dependency. The full source inventory is checked
even when the preview policy has a legacy waiver. Function definitions inside nested script
blocks and filters count as functions. Qualified `Join-Path`/`Import-Module` calls are checked.
Imports require an enabled `-DisableNameChecking` argument. `.profile.psd1` files are data
and are outside the executable naming rule, while remaining documented by the script index.

Returns `{ Check = 'ScriptLayout'; Files; State = 'Success' }`, or throws for a missing scripts
directory, parse failure or any violation. Reads only the supplied tree; does not execute it.
The convention is syntactic and cannot establish the meaning of an arbitrary verb, resolve
dynamic aliases or validate runtime side effects. `test/scripts/unit/lib/ScriptLayout.Tests.ps1` covers
valid names, malformed sources, nested functions, filters, import variants, inert comments and strings, and links.
The library is a module of `test/scripts/psmutant.config.json`.

<!-- script-contract:begin -->
## Execution contract

Purpose: Enforces RAC-PS-004 using inert PowerShell syntax trees, independently of legacy preview waivers.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 0.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
