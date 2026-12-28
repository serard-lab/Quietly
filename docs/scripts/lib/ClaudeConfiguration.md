# ClaudeConfiguration.psm1

<!-- script-source:begin -->
Source file: [`lib/ClaudeConfiguration.psm1`](../../../scripts/lib/ClaudeConfiguration.psm1)
<!-- script-source:end -->

Library of [Remove-DuplicateClaudeProjects.ps1](../Remove-DuplicateClaudeProjects.md). It removes from a Claude Code
configuration the projects listed twice because of the case of the drive letter, and restores the backup. Importing it
changes nothing.

```powershell
Import-Module ./scripts/lib/ClaudeConfiguration.psm1 -DisableNameChecking -ErrorAction Stop
Invoke-QuietScriptRemoveDuplicateClaudeProject -Path ./copy.json -WhatIf
Restore-QuietClaudeConfiguration -Path (Resolve-Path ./copy.json).Path -WhatIf
```

## Functions

| Function | Role |
| --- | --- |
| `ConvertFrom-QuietClaudeConfiguration` | Validates the bytes of a configuration and locates each entry of its top-level `projects` object: `{Text, Projects}`, each project `{Name, Start, End, Content}`. |
| `Get-QuietClaudeDuplicateProject` | Pairs the entries whose paths differ by the case of the drive letter only: `{Lower, Upper, Identical}`. |
| `Get-QuietClaudeTextWithoutProject` | The text without some entries; every other character is kept. |
| `Get-QuietClaudeBackup` | The newest `<file>.<UTC stamp>.bak`, or nothing. |
| `Invoke-QuietScriptRemoveDuplicateClaudeProject` | Orchestration of the script, with one `ShouldProcess`. |
| `Restore-QuietClaudeConfiguration` | `-Undo`: puts the newest backup back, with one `ShouldProcess`. |

Error codes:

- `ClaudeConfigurationMissing`: the file does not exist.
- `ClaudeConfigurationInvalid`: the file, or the backup to restore, is not a JSON object in UTF-8 without BOM, repeats a member name, or its `projects` is not an object. The error names the file, never its content.
- `ClaudeConfigurationChanged`: the file changed during the run; it is left alone.
- `ClaudeStillRunning`: a `claude` process runs. Under `-WhatIf` this is a warning.
- `ClaudeBackupMissing`: `-Undo` found no backup.

## Dependencies

.NET only: `System.Text.Json` validates the document. No other library.

## Side effects

- Writes the configuration file through a transient `<file>.quiet-new`, renamed over it.
- Writes `<file>.<UTC stamp>.bak` before a removal and `<file>.<UTC stamp>.undone` before a restoration. A restoration consumes the backup.

## Critical findings review

- The entries are cut out of the original text instead of writing the parsed document again ([ClaudeConfiguration.psm1:99](../../../scripts/lib/ClaudeConfiguration.psm1#L99)). `System.Text.Json` rewrites escapes, and fails on a string that ends in the middle of a surrogate pair, which Claude Code can store.
- Two entries are identical when their tokens are ([:95](../../../scripts/lib/ClaudeConfiguration.psm1#L95)): members in another order count as a difference, so both entries are kept.
- Only processes named `claude` are detected ([:136](../../../scripts/lib/ClaudeConfiguration.psm1#L136)). An installation that runs under `node` is not, and the Claude desktop application is, although it may not use this file.
- The file is compared with what was read just before the write ([:227](../../../scripts/lib/ClaudeConfiguration.psm1#L227)). A program that writes it between that comparison and the rename, a few milliseconds, would lose its change; the backup does not hold it.
- A write that fails after the backup leaves the backup, and the original in place.
- `-Undo` does not merge: what Claude Code wrote since the removal stays in the `.undone` file only.

## Verdict

Sound for a workstation tool: nothing is written without a copy of the previous content, and an unexpected file is
refused.

<!-- script-contract:begin -->
## Execution contract

Purpose: Lists the members of one JSON object of a tokenized document, in document order: {Name, Key, First, Last}.

Boundary: **Library**. Preview API: **Library**. Guarded functions: 2.

See [the complete review](../preview-support.md) for orchestration guards, delegated effects and static-analysis limits.
<!-- script-contract:end -->

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../../../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
