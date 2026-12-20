# PowerShellStrictness.psm1

<!-- script-source:begin -->
Source file: [`lib/PowerShellStrictness.psm1`](../../../scripts/lib/PowerShellStrictness.psm1)
<!-- script-source:end -->

## Purpose and usage

Checks that PowerShell sources are strict and require the latest stable PowerShell, and rewrites the ones
that are not. Entry points: [Test-PowerShellStrictness.ps1](../Test-PowerShellStrictness.md) and
[Sync-PowerShellStrictness.ps1](../Sync-PowerShellStrictness.md).

```powershell
Import-Module ./scripts/lib/PowerShellStrictness.psm1 -DisableNameChecking -ErrorAction Stop
$latest=Get-QuietPowerShellLatestVersion -WorkspaceRoot .                       # [version] 7.7.0
Get-QuietPowerShellSourceVersion -Path scripts/Get-Thing.ps1 -LatestVersion $latest  # version that this source requires
Get-QuietPowerShellSourceStrictness -Text $text -LatestVersion $latest          # string[] of violations
Get-QuietPowerShellStrictness -WorkspaceRoot . -LatestVersion $latest           # {Path, Violations} per file
Test-QuietPowerShellStrictness -WorkspaceRoot .                                 # result, or one coded error
ConvertTo-QuietStrictPowerShellSource -Text $text -LatestVersion $latest        # {Text, Changes}
Invoke-QuietScriptSyncPowerShellStrictness -WorkspaceRoot . -Apply -WhatIf      # previews every rewrite
```

| Function | Returns | Errors |
| --- | --- | --- |
| `Get-QuietPowerShellLatestVersion` | `StableVersion` of `build/powershell-hosts.lock.json`, as a `[version]` | `PowerShellStrictnessLockMissing`, `PowerShellStrictnessLockInvalid: content\|SchemaVersion\|StableVersion` |
| `Get-QuietPowerShellSourceVersion` | 7.6.0 for `scripts/Initialize-PowerShellHost.ps1`, `LatestVersion` for any other path | none |
| `Get-QuietPowerShellSourceStrictness` | the violations of one source text, in a fixed order | none: every input gives a list |
| `Get-QuietPowerShellStrictness` | one `{Path, Violations}` per `.ps1` and `.psm1` file, in ordinal path order | `PowerShellStrictnessRootMissing: <root>` |
| `Test-QuietPowerShellStrictness` | `{Check, Files, LatestVersion, State}`, `Success` or `NotApplicable` | the above, and `PowerShellStrictnessInvalid: <path>: <violation>; ...` |
| `ConvertTo-QuietStrictPowerShellSource` | `{Text, Changes}`: the rewritten text and `RequiresVersionAdded\|RequiresVersionRaised`, then `StrictModeAdded\|StrictModeMoved` | none: a text that does not parse comes back unchanged |
| `Invoke-QuietScriptSyncPowerShellStrictness` | `{Check, Files, Updated, Pending, Excluded, Remaining, State}`, `State` being `Updated`, `Preview` or `UpToDate` | the lock errors, `PowerShellStrictnessExcludeUnknown: <path>; ...`, and `PowerShellStrictnessNonCompliant: <path>; ...` without `Apply` |

Violations of one file:

| Code | Condition |
| --- | --- |
| `SyntaxInvalid` | the text does not parse; reported alone |
| `RequiresVersionMissing` | no `#requires -Version` |
| `RequiresVersionOutdated <declared> < <Major.Minor>` | the declared version is older than the latest minor version |
| `RequiresVersionAhead <declared> > <latest>` | the declared version is newer than the locked stable version |
| `StrictModeMissing` | no top-level statement is exactly `Set-StrictMode -Version Latest` |
| `StrictModeLate` | a top-level statement other than a function definition comes before it |
| `StrictModeOverridden line <n>` | any other `Set-StrictMode` command, at any depth, module-qualified or not |
| `LinkRejected` | a linked file or directory; never followed |
| `SourceTooLarge` | over `MaxBytes` (8 MiB by default); never read |
| `EncodingInvalid` | not UTF-8 |

## Dependencies and boundaries

No module import. The walk starts at the workspace root and skips what Git ignores or does not own:
`.git`, `.cache`, `.claude_tmp`, `.dotnet`, `.vs`, `.vagrant`, `.artifacts`, `artifacts`, `shards`,
`bin`, `obj`, `node_modules` and `third_party` at any depth, and every `lib` directory but the
versioned `scripts/lib`, `src/<name>/scripts/lib`, `test/scripts/unit/lib` and
`test/scripts/integration/lib`. Directory names compare case-sensitively; extensions do not, so
`X.PS1` is inspected. Sources are decoded as strict UTF-8, a byte order mark accepted, and parsed
with `System.Management.Automation.Language.Parser`. Nothing is imported or executed. Only
`Invoke-QuietScriptSyncPowerShellStrictness` writes, with `Apply`, one `ShouldProcess` call per source,
keeping its byte order mark and its line breaks.

## Critical review and tests

- The skipped directories mirror `.gitignore` instead of asking Git (`scripts/lib/PowerShellStrictness.psm1:142`).
  That keeps the check free of processes, but a new ignored directory holding PowerShell files
  shows up as violations until it is added here. It fails closed: it never hides a tracked file.
- Only the canonical text `Set-StrictMode -Version Latest` counts (`scripts/lib/PowerShellStrictness.psm1:107`).
  `-Version:Latest` or another case is reported, as the repository rules ask for one spelling.
- A `#requires` anywhere in the file counts, as PowerShell applies it wherever it appears. The rewrite
  raises it in place; a number in quotes or followed by `;`, which the parser also takes, is left to a
  hand edit and stays in `Remaining`.
- Statements of the `clean` block are not read: one there could not come first anyway.
- `PowerShellStrictness.Tests.ps1` covers every code with exact messages, every skipped directory and
  its case variant, a linked directory (a junction on Windows), the `MaxBytes` boundary, invalid UTF-8,
  a byte order mark, the applicability rules, the bootstrap exception, a 200-case property on header
  placement and a 300-case fuzz over hostile text that only documented codes come out. The rewrite has a
  case table (empty text, CRLF, `#!` lines, `param` and `using`, indentation, moved and kept declarations,
  every requirement form) and a 200-case property: a rewritten source passes the check, keeps its line
  breaks and does not change on a second pass. The sync tests cover `Apply`, `-WhatIf`, the preview error,
  exclusions, a byte order mark alone or before CRLF text, an empty file and every source it never rewrites.
  The integration tests run both entry points in a child process and prove what they write.

## Verdict

Sound and fully covered. The check is read-only; the rewrite is previewable and never touches a source it
cannot parse.

<!-- script-contract:begin -->
## Execution contract

Purpose: Requires every PowerShell script and module of a workspace to set strict mode first and to require the latest stable PowerShell.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 1.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
