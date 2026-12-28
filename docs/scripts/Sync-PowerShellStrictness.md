# Sync-PowerShellStrictness.ps1

<!-- script-source:begin -->
Source file: [`Sync-PowerShellStrictness.ps1`](../../scripts/Sync-PowerShellStrictness.ps1)
<!-- script-source:end -->

## Purpose and usage

```powershell
pwsh -NoProfile -File scripts/Sync-PowerShellStrictness.ps1                 # gate: reports, never writes
pwsh -NoProfile -File scripts/Sync-PowerShellStrictness.ps1 -Apply -WhatIf  # preview every write
pwsh -NoProfile -File scripts/Sync-PowerShellStrictness.ps1 -Apply          # rewrite the sources
```

Rewrites every `.ps1` and `.psm1` file that [Test-PowerShellStrictness.ps1](Test-PowerShellStrictness.md)
rejects, using [PowerShellStrictness.psm1](lib/PowerShellStrictness.md):

- a missing `#requires -Version` becomes the first line; a requirement that holds only the version, alone on its
  line, becomes exactly `#requires -Version <version>` on the first line, moved there from any other line; an
  older one is raised to the `Major.Minor` of the `StableVersion` of `build/powershell-hosts.lock.json`, or to 7.6
  for `scripts/Initialize-PowerShellHost.ps1`. A source that starts with `#!` is left as it is;
- `Set-StrictMode -Version Latest` goes on the second line, or, in a source with a `param` block, a `using`
  statement or a named block, on its own line before the first statement, with its indentation; a canonical
  declaration elsewhere, alone on its line, is removed;
- in an entry point that does not stop on errors, `$ErrorActionPreference='Stop'` follows that declaration;
- `ForEach-Object Name`, through any alias or `-MemberName`, becomes `ForEach-Object {$_.Name}`. A public method
  of `System.Object` (`ToString`, `GetType`, `GetHashCode`, `Equals`) becomes a call, `{$_.ToString()}`, since
  `ForEach-Object` calls a method of that name. Any other name is read as a property: the rewrite cannot type the
  input, so review it when the name is a method of some types only. A member name with arguments, a wildcard or a
  variable stays in `Remaining`.

Without `-Apply` it writes nothing and fails with `PowerShellStrictnessNonCompliant: <path>; ...` when a source
would change. `-Exclude` takes workspace-relative paths, with forward slashes, that are never rewritten; an
unknown path fails with `PowerShellStrictnessExcludeUnknown`. The result is
`{Check, Files, Updated, Pending, Excluded, Remaining, State}`; `Remaining` lists what no rewrite fixes.

## Dependencies and effects

Imports only its library. Writes only the rewritten sources, each after `ShouldProcess`, keeping their byte order
mark and their line breaks. Never rewritten: a link, a source over 8 MiB, one that is not UTF-8 or does not parse,
a requirement newer than the lock, an older one whose number is quoted or followed by a semicolon, any other
`Set-StrictMode` command, and code in a script block that PowerShell calls. No process, no network.

## Critical review

- Adding strict mode changes behaviour: an unset variable, a missing property or an index out of range then
  throws. So does stopping on errors: a non-terminating error of the script's own statements then ends it. The rewrite is syntactic; only the test suites of the touched code prove the result.
- A rewritten file loses its hash-bound read-only exception in `build/script-shouldprocess.json` until the
  exception is reviewed again.
- Every edit falls on a line or statement boundary or inside the `#requires` comment, so a source that parsed
  still parses; the unit tests check that a rewritten source passes the check and that a second pass changes nothing.
- Moving the declaration shifts the lines of a source, so the `#L` and `path:line` references of the docs to it
  must move with them.
- A requirement among other ones on its line (`#requires -PSEdition Core -Version 7.7`) is raised in place but
  not moved: split it by hand, and it stays in `Remaining` until then.

## Verdict

Mechanical and previewable. Run the affected suites after `-Apply`.

<!-- script-contract:begin -->
## Execution contract

Purpose: Rewrites every PowerShell script and module so that it requires the latest stable PowerShell, sets strict mode first, stops on errors when it is an entry point and uses script blocks with ForEach-Object.

Boundary: **Executable**. Preview API: **ShouldProcess**. Guarded functions: 0.

See [the complete review](preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
