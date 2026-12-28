# PowerShellStrictness.psm1

<!-- script-source:begin -->
Source file: [`lib/PowerShellStrictness.psm1`](../../../scripts/lib/PowerShellStrictness.psm1)
<!-- script-source:end -->

## Purpose and usage

Checks that PowerShell sources are strict, require the latest stable PowerShell, stop on errors when they are
entry points, never pass a member name to `ForEach-Object` and hold no code in the script blocks that PowerShell
calls itself, and rewrites the ones that are not. Entry points:
[Test-PowerShellStrictness.ps1](../Test-PowerShellStrictness.md) and [Sync-PowerShellStrictness.ps1](../Sync-PowerShellStrictness.md).

```powershell
Import-Module ./scripts/lib/PowerShellStrictness.psm1 -DisableNameChecking -ErrorAction Stop
$latest=Get-QuietPowerShellLatestVersion -WorkspaceRoot .                       # [version] 7.7.0
Get-QuietPowerShellSourceVersion -Path scripts/Get-Thing.ps1 -LatestVersion $latest  # version that this source requires
Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest -EntryPoint  # string[] of violations
Get-QuietPowerShellStrictness -WorkspaceRoot . -LatestVersion $latest           # {Path, Violations} per file
Test-QuietPowerShellStrictness -WorkspaceRoot .                                 # result, or one coded error
ConvertTo-QuietStrictPowerShellSource -Text $text -LatestVersion $latest        # {Text, Changes}
Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot . -Apply -WhatIf      # previews every rewrite
```

| Function | Returns | Errors |
| --- | --- | --- |
| `Get-QuietPowerShellLatestVersion` | `StableVersion` of `build/powershell-hosts.lock.json`, as a `[version]` | `PowerShellStrictnessLockMissing`, `PowerShellStrictnessLockInvalid: content\|SchemaVersion\|StableVersion` |
| `Get-QuietPowerShellSourceVersion` | 7.6.0 for `scripts/Initialize-PowerShellHost.ps1`, `LatestVersion` for any other path | none |
| `Get-QuietPowerShellSourceStrictness` | the violations of one source text, in a fixed order; `EntryPoint` adds the error preference rule and asks the blocks of the script itself to import their library | none: every input gives a list |
| `Get-QuietPowerShellStrictness` | one `{Path, Violations}` per `.ps1` and `.psm1` file, in ordinal path order | `PowerShellStrictnessRootMissing: <root>` |
| `Test-QuietPowerShellStrictness` | `{Check, Files, LatestVersion, State}`, `Success` or `NotApplicable` | the above, and `PowerShellStrictnessInvalid: <path>: <violation>; ...` |
| `ConvertTo-QuietStrictPowerShellSource` | `{Text, Changes}`: the rewritten text and `RequiresVersionAdded\|RequiresVersionRaised`, then `RequiresLineRewritten`, then `StrictModeAdded\|StrictModeMoved`, then `ErrorActionAdded`, then `MemberForEachReplaced` | none: a text that does not parse, or that starts with `#!`, comes back unchanged |
| `Invoke-QuietScriptSyncPowerShellStrictness` | `{Check, Files, Updated, Pending, Excluded, Remaining, State}`, `State` being `Updated`, `Preview` or `UpToDate` | the lock errors, `PowerShellStrictnessExcludeUnknown: <path>; ...`, and `PowerShellStrictnessNonCompliant: <path>; ...` without `Apply` |

Violations of one file:

| Code | Condition |
| --- | --- |
| `SyntaxInvalid` | the text does not parse; reported alone |
| `RequiresVersionMissing` | no `#requires -Version` |
| `RequiresVersionOutdated <declared> < <Major.Minor>` | the declared version is older than the latest minor version |
| `RequiresVersionAhead <declared> > <latest>` | the declared version is newer than the locked stable version |
| `RequiresLineMisplaced` | a requirement exists, but the first line is not exactly `#requires -Version <Major.Minor[.Patch]>` alone |
| `StrictModeMissing` | no top-level statement is exactly `Set-StrictMode -Version Latest` |
| `StrictModeLate` | it is not the first statement starting at line 2, column 1; or, in a source with a `param` block, a `using` statement or a named block, not the first statement after them |
| `StrictModeOverridden line <n>` | any other `Set-StrictMode` command, at any depth, module-qualified or not |
| `ErrorActionNotStopped` | an entry point, a `.ps1` file other than a `*.Tests.ps1` one, declares a `param` block but no top-level statement assigns `'Stop'` to `$ErrorActionPreference` |
| `MemberForEach line <n>` | a `ForEach-Object`, `%` or `foreach` command, at any depth, binds `MemberName`: under `-WhatIf`, `ForEach-Object Name` outputs nothing. Also a call that PowerShell's static binder cannot read, such as one with an unknown parameter written twice (`ForEach-Object Replace -X -X`): it passes a member name or cannot run. The rewrite leaves that one to a person |
| `InlineBlock line <n>` | a script block that PowerShell calls itself, at any depth, is not one call to a named function: see [below](#script-blocks-that-powershell-calls) |
| `LinkRejected` | a linked file or directory; never followed |
| `SourceTooLarge` | over `MaxBytes` (8 MiB by default); never read |
| `EncodingInvalid` | not UTF-8 |

## Script blocks that PowerShell calls

`InlineBlock` covers the `dynamicparam` blocks and the script blocks written in an `[ArgumentCompleter()]` or
`[ValidateScript()]` attribute or in a `Register-ArgumentCompleter` command. No test can call such a block alone or
double what it uses, and mutation judges neither a `param()` line nor an entry point, so its code goes to a function
with its own unit tests.

| Where | The block holds exactly |
| --- | --- |
| a function, a module, a Pester file, a dot-sourced part | one call |
| an entry point, outside a function | `Import-Module` of the library, then one call |

The call names a function `Verb-Noun`, module-qualified or not. A `param` block may precede it. Its arguments, and those
of the import, are variables (`@PSBoundParameters` included), constants, lists of them, types and members of `[IO.Path]`.
Everything else is code: another statement or command, a pipeline, `$_.Name`, `$bound['Name']`, an operator, `??`, a cast,
`"$x"`, `$()`, `@()`, a hashtable, a script block, a redirection. An empty block is reported too.

## Dependencies and boundaries

One module import, [AstSearch.psm1](AstSearch.md), which finds the commands of a source without a PowerShell call per node: the check went from about 17 s to about 6 s on the repository. The walk starts at the workspace root and skips what Git ignores or does not own:
`.git`, `.cache`, `.claude_tmp`, `.tmp`, `.dotnet`, `.vs`, `.vagrant`, `.artifacts`, `artifacts`, `shards`,
`bin`, `obj`, `node_modules` and `third_party` at any depth, and every `lib` directory but the
versioned `scripts/lib`, `src/<name>/scripts/lib`, `test/scripts/unit/lib` and
`test/scripts/integration/lib`. Directory names compare case-sensitively; extensions do not, so
`X.PS1` is inspected. Sources are decoded as strict UTF-8, a byte order mark accepted, and parsed
with `System.Management.Automation.Language.Parser`; each `ForEach-Object` command is bound with
`StaticParameterBinder`, which runs nothing. Nothing is imported or executed. Only
`Invoke-QuietScriptSyncPowerShellStrictness` writes, with `Apply`, one `ShouldProcess` call per source,
keeping its byte order mark and its line breaks.

## Critical review and tests

- The skipped directories mirror `.gitignore` instead of asking Git (`scripts/lib/PowerShellStrictness.psm1:325`).
  That keeps the check free of processes, but a new ignored directory holding PowerShell files
  shows up as violations until it is added here. It fails closed: it never hides a tracked file.
- Only the canonical text `Set-StrictMode -Version Latest` counts (`scripts/lib/PowerShellStrictness.psm1:122`).
  `-Version:Latest` or another case is reported, as the repository rules ask for one spelling.
- The header is read from the parser, not from text lines: the first token must be the `#requires` comment,
  alone on line 1 (`scripts/lib/PowerShellStrictness.psm1:194`), and the first statement of the AST must start
  at line 2, column 1. Before this rule, a declaration placed after every function, at the end of a module,
  passed: the check set function definitions aside. Applying the rule moved it in 233 sources.
- PowerShell takes a `#requires` anywhere in the file, so a misplaced one is a separate violation from a missing
  one. The rewrite moves a requirement that holds only the version to line 1. One among other requirements on its
  line is raised in place but not moved, and a number in quotes or followed by `;`, which the parser also takes,
  is not touched: both stay in `Remaining` for a hand edit.
- A source with a `param` block, a `using` statement or a named block cannot declare strict mode on line 2:
  PowerShell refuses a statement before them. Its help and attributes stay between the two.
- A `.ps1` file without a `param` block whose script help sat on line 2 now has it on line 3, behind the
  declaration, where `Get-Help` no longer reads it. Applying the rule did this to two Pester files only
  (`src/Core/test/Quietly.Tests/audit/Package.Tests.ps1`, `src/Git/test/Quietly.Git.Tests/Semantic.Tests.ps1`),
  whose block describes the file and is never asked for through `Get-Help`.
- A source that starts with `#!` cannot comply and is never rewritten; none exists in the repository.
- Statements of the `clean` block are not read: one there could not come first anyway.
- The rewrite gives no declaration to a source whose named blocks (`dynamicparam`, `begin`, `process`, `end`,
  `clean`) hold no statement: one after the blocks would not parse, and which block should hold it is a person's
  call. Such a source stays in `Remaining` as `StrictModeMissing`. Before this rule, the rewrite appended the
  declaration after a `clean` or `dynamicparam` block and broke the source.
- A `.ps1` file without a `param` block is taken for a part that another source dot-sources, such as a
  module's `src/*.ps1`: an error preference there would leak into the caller, so the rule skips it. An
  entry point that sets `'Continue'` after `'Stop'` passes; the check reads the first decision, not the last.
- The binder cannot type a variable, so `ForEach-Object $name` binds `Process` and passes. The rewrite leaves
  a member name with arguments, a wildcard or a variable to a hand edit, in `Remaining`.
- The rewrite cannot type the input either. It calls the public methods of `System.Object` (`ToString`,
  `GetType`, `GetHashCode`, `Equals`), which every object has, and reads any other name as a property. Its first
  application read `ForEach-Object ToString` as `{$_.ToString}`, which returns the method instead of calling it,
  in `scripts/lib/SqliteDocumentation.psm1`; the SqliteDocumentation tests caught it.
- `InlineBlock` reads the syntax only. It cannot tell a function from a cmdlet, so `{ Test-Path $_ }` passes, and it
  does not find a block that `Register-ArgumentCompleter` takes from a variable. The rewrite leaves it to a person,
  in `Remaining`. When the rule was added, it named the 17 blocks that 15 entry points still held, and no other.
- `PowerShellStrictness.Tests.ps1` covers every code with exact messages, every skipped directory and
  its case variant, a linked directory (a junction on Windows), the `MaxBytes` boundary, invalid UTF-8,
  a byte order mark, the applicability rules, the bootstrap exception, a 200-case property on header
  placement (a header after any body is misplaced) and a 300-case fuzz over hostile text that only documented
  codes come out. The rewrite has a case table (empty text, CRLF, `param` and `using`, indentation, moved and kept
  declarations, a declaration at the end of a module or behind a blank or comment line, every requirement form,
  a requirement moved up from a later line or indented on the first one, a requirement after code on its line or repeated,
  which are raised in place, a one-number requirement of a latest X.0, the error preference after or with the
  declaration and with its indentation, every member form, a repeated `-MemberName`, a call that cannot be bound, another command that binds
  `MemberName`),
  the `#!` sources and the named blocks without a statement it leaves alone, and two 200-case properties, whose
  generator also puts a comment above the requirement: a rewritten source, entry point or not, passes the check,
  keeps its line breaks and does not change on a second pass. The fuzz runs in both modes. The sync tests cover
  `Apply`, `-WhatIf`, the preview error, exclusions, a byte order mark alone or before CRLF text, an empty file and
  every source it never rewrites.
  `InlineBlock` has a case table of accepted blocks and one of rejected blocks, each rejected for one reason.
  The integration tests run both entry points in a child process and prove what they write.
- `HostCalledBlocks.Tests.ps1` lets PowerShell call the blocks of the entry points themselves, in one child process.

## Verdict

Sound. The check is read-only; the rewrite is previewable and never touches a source it cannot parse. The
two-line header rule and the four-pass rewrite are covered by the unit and integration tests above. Their first PSMutant
campaign (run 50720626353, batch 15) left 38 survivors: tests now kill them, the guards no input reaches are gone,
and three true equivalents are declared above their lines.

<!-- script-contract:begin -->
## Execution contract

Purpose: Requires strict mode first, the latest stable PowerShell, Stop in entry points, no member name passed to ForEach-Object and no code in the script blocks that PowerShell calls, in every script and module.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
